// #111 ordinary-sync experiment. Keep the shipping first-load workflow separate.
import { getSetting, SpaceChanged, spaceIdentity, withoutSyncMark, type LiftDB, type RecordKind } from '../../db/db';
import { isValidRecord } from '../../domain/validate';
import { changedPrograms, cursorKey, MAX_ROUNDS, pendingCount, spaceRecordSet, type SpaceSyncOptions } from '../engine';
import { mergeAll, readRefused, replicate, same as equal, type RemoteRow, type Replicated } from '../replicator';
import { combine, ReviewNeeded, sameChoice, version, type Decision, type Plan, type Review } from './choice';
import { ReviewChanged, type GoalRemote } from './protocol';

export type Settle = NonNullable<SpaceSyncOptions['settle']>;

// Preflight only, before reconcileRestoredGoals or any upload. The complete
// trained-week/structure review must still run before a first load can finish.
export async function stagedReviews(d: LiftDB, remote: GoalRemote) {
  return d.syncWrite(async () => {
    const loading = await d.loadingNow();
    const shown = await spaceIdentity(d);
    if (loading?.space !== remote.space || !loading.local || shown.id !== remote.space) throw new SpaceChanged();
    const rows = (await d.staged.toArray()).filter(row => row.kind === 'setPlans');
    const locals = await d.setPlans.bulkGet(rows.map(row => row.id));
    const pending: Review[] = [];
    for (const [i, row] of rows.entries()) {
      const here = locals[i];
      if (!here) continue;
      const local = withoutSyncMark(here) as Plan;
      try {
        combine({ local, remote: row.data as Plan, rev: row.rev }, local.updatedAt >= row.updated_at);
      } catch (error) {
        if (!(error instanceof ReviewNeeded)) throw error;
        pending.push({ ...error.pair, space: remote.space, account: remote.account, destination: shown.token });
      }
    }
    return pending;
  });
}

export async function check(d: LiftDB, remote: GoalRemote, destination: string, slots?: ReadonlySet<string>) {
  remote.checkAccount();
  const { space } = remote;
  const shown = await spaceIdentity(d);
  if (space !== shown.id || destination !== shown.token) throw new SpaceChanged();
  if (await d.loadingNow()) throw new Error('finish first load first');
  // Another pass can mark the same payload refused during a pull or
  // decision request. Check again inside the cursor/receipt transaction.
  const refused = await readRefused(d, spaceRecordSet(space).refusedKey);
  if (refused.some(r => r.kind === 'setPlans' && (!slots || slots.has(r.id)))) throw new Error('review refused plans first');
}

// The replicator calls stage inside the transaction advancing the cursor.
// Re-read the local rows here, after the network round trip. On a conflict
// the transaction aborts, retaining the original cursor and both versions.
async function apply(d: LiftDB, space: string, rows: readonly RemoteRow<RecordKind>[], out: Replicated<RecordKind>) {
  const ordinary: RemoteRow<RecordKind>[] = [];
  for (const row of rows) {
    if (row.kind !== 'setPlans') { ordinary.push(row); continue; }
    const plans = d.recordTable('setPlans');
    const stored = await plans.get(row.id);
    if (!stored) { ordinary.push(row); continue; }
    const local = withoutSyncMark(stored) as Plan;
    const remote = row.data as Plan;
    const plan = combine({ local, remote, rev: row.rev }, stored.dirty === 1 && local.updatedAt >= row.updated_at);
    const dirty = !equal(plan, remote);
    const changed = !equal(local, plan);
    if (changed || dirty !== (stored.dirty === 1)) {
      await plans.put(dirty ? { ...plan, dirty: 1 } : plan);
      if (changed) out.changed.push({ kind: 'setPlans', data: plan });
    }
  }
  await mergeAll(d, spaceRecordSet(space), ordinary, out);
}

export async function sync(d: LiftDB, remote: GoalRemote, settle?: Settle, pullOnly = false,
                           writable?: readonly RecordKind[]): Promise<Review | undefined> {
  const { space, account } = remote;
  const destination = (await spaceIdentity(d)).token;
  const checkDestination = () => check(d, remote, destination);
  await remote.compatible();
  await checkDestination();
  // A page and its cursor commit together. A later page can still be
  // interrupted or need review. Remember unfinished work under the same
  // space-scoped prefix until the follow-up transaction commits.
  const unfinished = cursorKey(space) + ':goals';
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const pages: Replicated<RecordKind> = { changed: [], pushed: 0, refused: 0, pulled: 0 };
    try {
      const prior = settle ? Number(await getSetting(unfinished, d) ?? 0) : 0;
      let received = prior;
      const sent = await replicate(d, {
        ...spaceRecordSet(space), checkDestination,
        async stage(store, rows) {
          await apply(store, space, rows, pages);
          if (settle && rows.length) {
            received += rows.length;
            await store.settings.put({ key: unfinished, value: String(received) });
          }
        },
      }, remote, { staged: true, pullOnly, writable });
      if (sent.refused) throw new Error('records refused');
      const updates = [...sent.changed, ...pages.changed];
      const programs = changedPrograms(updates);
      for (const { kind, data } of updates) if (kind === 'setPlans') programs.add((data as Plan).programId);
      if (settle && (received || programs.size)) await d.asSyncRun(async () => {
        await checkDestination();
        // Just like a resumed first load, earlier pages may have affected
        // any program. Do this once after the whole pull succeeds.
        if (prior) for (const id of await d.programs.toCollection().primaryKeys()) programs.add(id);
        await settle({ changedPrograms: programs, pulled: received, pushed: sent.pushed, refused: sent.refused });
        await d.settings.delete(unfinished);
        remote.checkAccount();
      });
      if (pullOnly || !await pendingCount(d)) return;
    } catch (error) {
      if (!(error instanceof ReviewNeeded)) throw error;
      await checkDestination();
      return { ...error.pair, space, account, destination };
    }
  }
  throw new Error('manual goal sync has not settled');
}

export async function resolve(d: LiftDB, remote: GoalRemote, review: Review, side: Decision['side'], settle?: Settle) {
  return resolveBatch(d, remote, [{ ...review, side }], settle);
}

export async function resolveBatch(d: LiftDB, remote: GoalRemote, choices: (Review & Decision)[], settle?: Settle,
                                   verify?: () => Promise<void>) {
  const { account, space } = remote;
  const destination = choices[0]?.destination;
  if (!destination || choices.some(c => c.account !== account || c.space !== space || c.destination !== destination)) {
    throw new SpaceChanged();
  }
  const expected = new Map(choices.map(c => [c.local.id, c]));
  if (expected.size !== choices.length || expected.size > 500) throw new Error('invalid goal review');
  const slots = new Set(expected.keys());
  const recheck = async () => {
    await check(d, remote, destination, slots);
    await verify?.();
    const current = await d.setPlans.bulkGet(choices.map(c => c.local.id));
    for (const [index, row] of current.entries()) {
      if (!row || !equal(withoutSyncMark(row) as Plan, choices[index]!.local)) throw new ReviewChanged();
    }
  };
  await remote.compatible();
  await d.syncWrite(recheck);
  const rows = choices.map(({ local }) => ({ kind: 'setPlans' as const, id: local.id, data: local, updated_at: local.updatedAt }));
  const decisions = choices.map(({ local, remote, rev, side, binding }) => ({ local, remote, rev, side, ...(binding && { binding }) }));
  const response = choices.length === 1
    ? await remote.decide(rows[0]!, decisions[0]!)
    : await remote.decideAll(rows, decisions);
  for (const row of response) {
    const decision = expected.get(row.id);
    const plan = row.data as Plan;
    if (!decision || row.refused || row.kind !== 'setPlans' || plan.id !== row.id || !isValidRecord(row.kind, plan) ||
        plan.deletedAt != null || row.updated_at !== plan.updatedAt || !Number.isSafeInteger(row.rev) || row.rev <= decision.rev ||
        plan.programId !== decision.local.programId || plan.exerciseId !== decision.local.exerciseId ||
        plan.week !== decision.local.week || plan.setNumber !== decision.local.setNumber || plan.createdAt !== decision.local.createdAt ||
        !sameChoice(plan, decision[decision.side]) || version(plan) <= Math.max(version(decision.local), version(decision.remote))) {
      throw new Error('invalid review reply');
    }
    expected.delete(row.id);
  }
  if (expected.size) throw new Error('invalid review reply');
  await d.syncWrite(async () => {
    await recheck();
    await d.setPlans.bulkPut(response.map(row => row.data as Plan));
  });
  if (settle) await d.asSyncRun(async () => {
    await check(d, remote, destination, slots);
    await settle({ changedPrograms: new Set(choices.map(c => c.local.programId)), pushed: choices.length, pulled: 0, refused: 0 });
  });
}
