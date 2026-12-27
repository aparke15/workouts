// Synthetic #109/#111 experiment. Model one untrained manual choice in a
// personal backup. Never let this shortcut decide a trained week or a copy.
import { isDeepStrictEqual } from 'node:util';
import { getSetting, SPACE_LOADING, spaceIdentity, SpaceChanged, TABLES, withoutSyncMark, type LiftDB } from '../../db/db';
import { SESSION_KEY } from '../../db/workout';
import { reconcileRestoredGoals } from '../../db/restoredGoals';
import type { SetLog } from '../../domain/types';
import { cursorKey, spaceRecordSet, syncOnce } from '../engine';
import { mergeAll, refusedRecords } from '../replicator';
import { combine, sameChoice, withChoice, type Decision, type Plan, type Review } from './choice';
import { resolve, stagedReviews, sync } from './replica';
import type { GoalRemote } from './server';

// Like the shipped trained-week review, re-read on restart. Tests use tiny
// synthetic histories. No comparison or record is written to a log or URL.
const receipts = new WeakMap<Review, string>();

async function guardLoad(d: LiftDB, remote: GoalRemote, destination: string) {
  const shown = await spaceIdentity(d);
  const loading = await d.loadingNow();
  if (shown.id !== remote.space || shown.token !== destination || !shown.personal || shown.role !== 'trainer' ||
      !loading?.local?.length || loading.space !== remote.space) throw new SpaceChanged();
}

async function refresh(d: LiftDB, remote: GoalRemote, destination: string) {
  const checkDestination = () => guardLoad(d, remote, destination);
  await checkDestination();
  await syncOnce(d, remote, remote.space, { pullOnly: true, staged: true, checkDestination });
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
    if (!here || here.deletedAt != null || !isDeepStrictEqual(JSON.parse(JSON.stringify(withoutSyncMark(here))), there)) {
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

export async function previewFirst(d: LiftDB, remote: GoalRemote) {
  const { token } = await spaceIdentity(d);
  await refresh(d, remote, token);
  return d.syncWrite(async () => {
    await guardLoad(d, remote, token);
    const { review, receipt } = await inspect(d, remote);
    receipts.set(review, receipt);
    return review;
  });
}

export async function confirmFirst(d: LiftDB, remote: GoalRemote, shown: Review, side: Decision['side'],
                                   settle: (program: string) => Promise<void>) {
  if (shown.account !== remote.account || shown.space !== remote.space) throw new SpaceChanged();
  if (!receipts.has(shown) || (side !== 'local' && side !== 'remote')) throw new Error('review changed');
  await refresh(d, remote, shown.destination);
  const ready = await d.transaction('rw', [...TABLES], async () => {
    await guardLoad(d, remote, shown.destination);
    const { review, rows, receipt } = await inspect(d, remote);
    if (!isDeepStrictEqual(review, shown) || receipts.get(shown) !== receipt) throw new Error('review changed');
    await d.syncWrite(async () => {
      const plans = rows.filter(row => row.kind === 'setPlans');
      const table = d.recordTable('setPlans');
      const old = await table.bulkGet(plans.map(row => row.id));
      const cursor = await getSetting(cursorKey(remote.space), d);
      const preferred = await reconcileRestoredGoals(d, rows, cursor, true);
      await mergeAll(d, spaceRecordSet(remote.space), rows, { changed: [], pushed: 0, pulled: 0, refused: 0 }, preferred);
      for (const [index, row] of plans.entries()) {
        const before = old[index];
        if (!before) continue;
        const merged = await d.setPlans.get(row.id);
        if (!merged) throw new Error('slot changed');
        const local = withoutSyncMark(before) as Plan;
        const incoming = row.data as Plan;
        const base = withoutSyncMark(merged) as Plan;
        // Keep the ambiguous local value until the server acknowledges a
        // decision against the exact remote revision. A crash in between
        // leaves the two choices available to ordinary sync.
        const pending = row.id === review.local.id;
        const next = pending ? withChoice(base, local) : combine({ local, remote: incoming, rev: row.rev },
          !preferred?.has(row.id) && before.dirty === 1 && local.updatedAt >= row.updated_at);
        await table.put(pending || !isDeepStrictEqual(next, incoming) ? { ...next, dirty: 1 } : next);
      }
      await d.staged.clear();
    });
    await d.asSyncRun(async () => {
      for (const id of await d.programs.toCollection().primaryKeys()) await settle(id);
    });
    const stored = await d.recordTable('setPlans').get(review.local.id);
    if (!stored || stored.dirty !== 1) throw new Error('slot changed');
    const merged = withoutSyncMark(stored) as Plan;
    if (merged.deletedAt != null || merged.createdAt !== review.local.createdAt ||
        merged.programId !== review.local.programId || merged.exerciseId !== review.local.exerciseId ||
        merged.week !== review.local.week || merged.setNumber !== review.local.setNumber ||
        !sameChoice(merged, review.local) || merged.overrideAt !== review.local.overrideAt) throw new Error('slot changed');
    await d.settings.delete(SPACE_LOADING);
    return { ...review, local: merged };
  });
  receipts.delete(shown);
  await d.readLoading();
  await resolve(d, remote, ready, side, settle);
  return sync(d, remote, settle);
}
