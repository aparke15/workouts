// #109/#111 synthetic personal-space rehearsal. All choices go through the
// normal first-load transaction, including trained weeks and blocked copies.
import { getSetting, SPACE_LOADING, spaceIdentity, SpaceChanged, TABLES, withoutSyncMark, type LiftDB } from '../../db/db';
import { SESSION_KEY } from '../../db/workout';
import { GoalConflict, GoalsChanged, reconcileRestoredGoals, verifyResolution, type GoalResolution } from '../../db/restoredGoals';
import type { SetLog } from '../../domain/types';
import { cursorKey, spaceRecordSet, syncOnce } from '../engine';
import { mergeAll, refusedRecords, same } from '../replicator';
import { combine, explicit, sameChoice, withChoice, type Decision, type Plan, type Review } from './choice';
import { resolveBatch, stagedReviews, sync, type Settle } from './replica';
import type { GoalRemote } from './protocol';

// Like the shipped trained-week review, re-read on restart. Tests use tiny
// synthetic histories. No comparison or record is written to a log or URL.
const receipts = new WeakMap<GoalConflict, { account: string; space: string; token: string }>();
const single = new WeakMap<Review, { receipt: string; review: GoalConflict }>();

async function guardLoad(d: LiftDB, remote: GoalRemote, destination: string) {
  remote.checkAccount();
  const shown = await spaceIdentity(d);
  const loading = await d.loadingNow();
  if (shown.id !== remote.space || shown.token !== destination || !shown.personal || shown.role !== 'trainer' ||
      !loading?.local?.length || loading.space !== remote.space) throw new SpaceChanged();
}

async function refresh(d: LiftDB, remote: GoalRemote, destination: string) {
  await remote.compatible();
  const checkDestination = () => guardLoad(d, remote, destination);
  await checkDestination();
  return syncOnce(d, remote, remote.space, { pullOnly: true, staged: true, checkDestination });
}

async function inspect(d: LiftDB, remote: GoalRemote) {
  const candidates = await stagedReviews(d, remote);
  const review = candidates[0];
  if (!review || candidates.length !== 1 || await getSetting(SESSION_KEY, d) || (await refusedRecords(d)).length) {
    throw new Error('requires full training review');
  }
  const { local } = review;
  const rows = await d.staged.toArray();
  const links = await d.exercises.get(local.exerciseId);
  if (!links || links.programId !== local.programId) throw new Error('structure changed');
  for (const [kind, id] of [['programs', local.programId], ['days', links.dayId], ['exercises', links.id]] as const) {
    const here = await d.recordTable(kind).get(id);
    const there = rows.find(r => r.kind === kind && r.id === id)?.data;
    if (!here || here.deletedAt != null || !same(withoutSyncMark(here), there)) {
      throw new Error('structure changed');
    }
  }
  const trained = (log: SetLog) => log.deletedAt == null && log.exerciseId === local.exerciseId && log.week === local.week;
  if ((await d.setLogs.toArray()).some(trained) || rows.some(r => r.kind === 'setLogs' && trained(r.data as SetLog))) {
    throw new Error('requires full training review');
  }
  const receipt = JSON.stringify([review, rows, await d.settings.toArray(), await d.setPlans.toArray(),
    await d.setLogs.toArray(), await d.exercises.toArray(), await d.days.toArray(), await d.programs.toArray()]);
  return { review, rows, receipt };
}

// Retain the single-slot entry point for the original backup regressions.
// Its deliberately narrower contract cannot silently settle a full review.
export async function previewFirst(d: LiftDB, remote: GoalRemote) {
  const { token } = await spaceIdentity(d);
  await refresh(d, remote, token);
  const result = await d.syncWrite(async () => {
    await guardLoad(d, remote, token);
    return inspect(d, remote);
  });
  const review = await compare(d, remote, token);
  if (review.blocked || review.groups.length !== 1 || !review.groups[0]?.manualOnly ||
      review.groups[0].sets.length !== 1) throw new Error('requires full training review');
  single.set(result.review, { receipt: result.receipt, review });
  return result.review;
}

export async function confirmFirst(d: LiftDB, remote: GoalRemote, shown: Review, side: Decision['side'],
                                   settle: Settle) {
  if (shown.account !== remote.account || shown.space !== remote.space) throw new SpaceChanged();
  const first = single.get(shown);
  if (!first || (side !== 'local' && side !== 'remote')) throw new Error('review changed');
  return finishFirst(d, remote, settle, { review: first.review, sides: [side === 'local' ? 'local' : 'incoming'] },
    async () => {
      const { review, receipt } = await inspect(d, remote);
      if (!same(review, shown) || first.receipt !== receipt) throw new Error('review changed');
    });
}

// Use the real grouping, structure checks, liveness guards and copy preview.
// This transaction always aborts, including when there is nothing to show.
function remember(error: unknown, remote: GoalRemote, token: string): GoalConflict {
  if (!(error instanceof GoalConflict)) throw error;
  remote.checkAccount();
  receipts.set(error, { account: remote.account, space: remote.space, token });
  return error;
}

async function compare(d: LiftDB, remote: GoalRemote, token: string): Promise<GoalConflict> {
  try {
    await d.transaction('rw', [...TABLES], async () => {
      await guardLoad(d, remote, token);
      if ((await refusedRecords(d)).length) throw new Error('review refused records first');
      const ids = new Set((await stagedReviews(d, remote)).map(r => r.local.id));
      await reconcileRestoredGoals(d, await d.staged.toArray(), await getSetting(cursorKey(remote.space), d),
        true, undefined, ids);
      throw new Error('no goal comparison');
    });
  } catch (error) {
    return remember(error, remote, token);
  }
  throw new Error('comparison did not abort');
}

export async function previewTraining(d: LiftDB, remote: GoalRemote) {
  const { token } = await spaceIdentity(d);
  await refresh(d, remote, token);
  return compare(d, remote, token);
}

export async function finishFirst(d: LiftDB, remote: GoalRemote, settle: Settle,
                                  resolution?: GoalResolution, extraCheck?: () => Promise<void>) {
  const { token } = await spaceIdentity(d);
  const identity = resolution && receipts.get(resolution.review);
  if (resolution && (!identity || identity.account !== remote.account || identity.space !== remote.space ||
      identity.token !== token)) throw new SpaceChanged();
  const pulled = await refresh(d, remote, token);
  const ready = await d.transaction('rw', [...TABLES], async () => {
    await guardLoad(d, remote, token);
    if ((await refusedRecords(d)).length) throw new Error('review refused records first');
    await extraCheck?.();
    const comparisons = await stagedReviews(d, remote);
    const rows = await d.staged.toArray();
    const choices = new Map<string, Decision['side']>();
    if (resolution && resolution.sides !== 'copy') {
      const { sides } = resolution;
      for (const [i, group] of resolution.review.groups.entries()) {
        for (const { local } of group.sets) choices.set(local.id, sides[i] === 'local' ? 'local' : 'remote');
      }
    }
    const pending = new Set(comparisons.map(r => r.local.id));
    await d.syncWrite(async () => {
      const plans = rows.filter(row => row.kind === 'setPlans');
      const table = d.recordTable('setPlans');
      const cursor = await getSetting(cursorKey(remote.space), d);
      const preferred = await reconcileRestoredGoals(d, rows, cursor, true, resolution, pending);
      // A copy has already moved the phone's records. Never combine those
      // choices back into the account's original slots.
      const old = await table.bulkGet(plans.map(row => row.id));
      await mergeAll(d, spaceRecordSet(remote.space), rows, { changed: [], pushed: 0, pulled: 0, refused: 0 }, preferred);
      for (const [index, row] of plans.entries()) {
        const before = old[index];
        if (!before) continue;
        const merged = await d.setPlans.get(row.id);
        if (!merged) throw new GoalsChanged();
        const local = withoutSyncMark(before) as Plan;
        const incoming = row.data as Plan;
        const base = withoutSyncMark(merged) as Plan;
        // Keep the old local choice until an exact revision is acknowledged.
        // A crash after this transaction leaves the ordinary review available.
        const held = pending.has(row.id);
        let next = held ? withChoice(base, local) : combine({ local, remote: incoming, rev: row.rev },
          !preferred?.has(row.id) && before.dirty === 1 && local.updatedAt >= row.updated_at);
        // A trained-week decision can deliberately reselect the older of
        // two dated values. That is a new edit. Unknown or tied clocks
        // always wait for the reviewed server revision instead.
        const side = choices.get(row.id);
        if (side && !held) {
          const chosen = side === 'local' ? local : incoming;
          if (!sameChoice(next, chosen)) next = explicit(next, chosen.override, Date.now());
        }
        await table.put(held || !same(next, incoming) ? { ...next, dirty: 1 } : next);
      }
      await d.staged.clear();
    });
    await d.asSyncRun(async () => {
      await settle({ ...pulled, pulled: rows.length, changedPrograms: new Set(await d.programs.toCollection().primaryKeys()) });
    });
    await verifyResolution(d, resolution, pending);
    const decisions: (Review & Decision)[] = [];
    if (resolution?.sides !== 'copy') for (const review of comparisons) {
      const side = choices.get(review.local.id);
      const stored = await d.recordTable('setPlans').get(review.local.id);
      if (!side || !stored || stored.dirty !== 1) throw new GoalsChanged();
      const local = withoutSyncMark(stored) as Plan;
      if (local.deletedAt != null || local.createdAt !== review.local.createdAt ||
          local.programId !== review.local.programId || local.exerciseId !== review.local.exerciseId ||
          local.week !== review.local.week || local.setNumber !== review.local.setNumber ||
          !sameChoice(local, review.local) || local.overrideAt !== review.local.overrideAt) throw new GoalsChanged();
      decisions.push({ ...review, local, side });
    }
    if (decisions.length > 500) throw new Error('review exceeds one atomic batch');
    await d.settings.delete(SPACE_LOADING);
    remote.checkAccount();
    return decisions;
  }).catch(error => {
    // The account runner can surface a comparison without first using
    // previewTraining. Bind it to the same account and loading generation.
    throw remember(error, remote, token);
  });
  if (resolution) receipts.delete(resolution.review);
  await d.readLoading();
  if (ready.length) await resolveBatch(d, remote, ready, settle);
  return sync(d, remote, settle);
}
