import { RECORD_KINDS, SPACE_LOADING, SpaceChanged, spaceIdentity, TABLES, getSetting, stagesPages, type LiftDB, type Loading, type RecordKind } from '../db/db';
import { loadProgram } from '../db/repo';
import { frozenWeeksFor } from '../domain/progress';
import { reconcileRestoredGoals } from '../db/restoredGoals';
import { CLIENT_WRITABLE, programOf } from '../domain/kinds';
import type { ID } from '../domain/types';
import { isValidRecord } from '../domain/validate';
import { REFUSED_PREFIX, mergeAll, pendingIn, replicate, type Change, type RecordSet, type Remote } from './replicator';

/*
 * Space records: the programs and logs of one space, synced by the replicator (replicator.ts)
 * against a remote bound to that space.
 */

export interface SyncResult {
  pushed: number;
  pulled: number;
  /** Pushed records the server refused (kept here, see replicator.ts). */
  refused: number;
  /** Programs whose structure or logs changed remotely (their goals may need regenerating). */
  changedPrograms: Set<ID>;
}

/** Kept as it is: renaming it would make phones already in use pull the whole space again. */
export const cursorKey = (space: ID) => `sync.cursor:${space}`;

const refusedKey = (space: ID) => `${REFUSED_PREFIX}:${space}`;

export const spaceRecordSet = (space: ID): RecordSet<RecordKind> => ({
  kinds: RECORD_KINDS,
  cursorKey: cursorKey(space),
  refusedKey: refusedKey(space),
  isValid: isValidRecord,
  stage: (d, rows) => d.stage(rows),
});

/** What a client may write to a trainer's space (the server refuses anything else); see domain/kinds.ts. */
export { CLIENT_WRITABLE };

export const pendingCount = (d: LiftDB): Promise<number> => pendingIn(d, RECORD_KINDS);

/**
 * The programs whose goals may need regenerating. Plan-only changes don't: the sender already
 * regenerated.
 */
export function changedPrograms(changes: Change<RecordKind>[]): Set<ID> {
  const out = new Set<ID>();
  for (const { kind, data } of changes) {
    if (kind === 'setPlans' || kind === 'workouts') continue;
    const p = programOf(kind, data);
    if (p) out.add(p);
  }
  return out;
}

/** Syncs one space. `remote` is bound to the same space. */
export async function syncOnce(d: LiftDB, remote: Remote<RecordKind>, space: ID, opts: { writable?: readonly RecordKind[]; pullOnly?: boolean; staged?: boolean; checkDestination?: () => Promise<void> } = {}): Promise<SyncResult> {
  const r = await replicate(d, { ...spaceRecordSet(space), checkDestination: opts.checkDestination }, remote, opts);
  return { pushed: r.pushed, pulled: r.pulled, refused: r.refused, changedPrograms: changedPrograms(r.changed) };
}

/** Rounds of push and pull in one sync of the space: pulled changes can make more to push (regenerated goals). */
export const MAX_ROUNDS = 3;

export interface SpaceSyncOptions {
  /** The runner's persisted destination when membership settled, before other requests completed. */
  destination?: string;
  writable?: readonly RecordKind[];
  /**
   * The sync run's follow-up to each round, such as regenerating the programs it changed. It may
   * write the space even while it loads, in one transaction on `d`.
   */
  settle?: (r: SyncResult) => Promise<void>;
}

/**
 * Brings the shown space up to date: rounds of syncOnce, each followed by `settle`, until
 * nothing is waiting to go up (at most MAX_ROUNDS).
 *
 * A pull without a cursor is a first load (see Loading in db.ts), and comes first, on its own:
 * its pages are staged (or, with nothing of the phone's own in the space, written straight in,
 * where nothing can show or change them), then in one transaction merged into the space, settled
 * (every program) and marked loaded. Nothing goes up until it's over, so "nothing waiting" means
 * it is. Cut off partway, or if settling fails, it stays loading with what has come so far, and
 * the next sync carries on from the cursor. A catch-up starts again from 0 too, but has a cursor
 * and the space here: it isn't a first load.
 */
export async function syncSpace(d: LiftDB, remote: Remote<RecordKind>, space: ID, opts: SpaceSyncOptions = {}): Promise<void> {
  const initial = await spaceIdentity(d);
  if (opts.destination !== undefined && (initial.id !== space || initial.token !== opts.destination)) throw new SpaceChanged();
  if (initial.id !== undefined && initial.id !== space) throw new SpaceChanged();
  const checkDestination = async () => {
    if ((await spaceIdentity(d)).token !== initial.token) throw new SpaceChanged();
  };
  const settle = opts.settle;
  let loading = await d.loadingNow();
  // Another space's load (or one not yet given its space) isn't this one's to carry on.
  if (loading && loading.space !== space) throw new Error("this phone is still loading another space. it'll carry on with that one first.");
  if (!loading) {
    // The programs here are read in the transaction that starts the load, so one made just then
    // is either among them or made during the load, never neither (and unwritable till it ends).
    await d.syncWrite(async () => {
      await checkDestination();
      if ((await d.loadingNow()) || (await getSetting(cursorKey(space), d)) !== undefined) return;
      const here = (await d.programs.toCollection().primaryKeys()).map(String);
      await d.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ space, ...(here.length ? { local: here } : {}) } satisfies Loading) });
    });
    await d.readLoading();
    loading = await d.loadingNow();
    if (loading && loading.space !== space) throw new Error("this phone is still loading another space. it'll carry on with that one first.");
  }
  if (loading) {
    const r = await syncOnce(d, remote, space, { checkDestination, pullOnly: true, staged: stagesPages(loading) });
    await d.transaction('rw', [...TABLES], async () => {
      await checkDestination();
      await d.syncWrite(() => unstage(d, space));
      // Every program, not just those this run pulled: an earlier run may have pulled the rest.
      for (const id of await d.programs.toCollection().primaryKeys()) r.changedPrograms.add(id);
      if (settle) await d.asSyncRun(() => settle(r));
      await d.settings.delete(SPACE_LOADING);
    });
    await d.readLoading();
  }
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const r = await syncOnce(d, remote, space, { checkDestination, writable: opts.writable });
    if (settle) await d.asSyncRun(async () => {
      await checkDestination();
      await settle(r);
    });
    if ((await pendingCount(d)) === 0) break;
  }
  await d.readLoading();
}

/**
 * Merges a first load's staged rows into the space as a pull would have (mergeAll): the phone's
 * own records stay where they're at least as new and not yet pushed, otherwise the server's copy
 * wins. Call inside syncWrite, in the transaction that settles the load.
 */
async function unstage(d: LiftDB, space: ID): Promise<void> {
  const out = { pushed: 0, pulled: 0, refused: 0, changed: [] };
  const rows = await d.staged.toArray();
  const changed = await reconcileRestoredGoals(d, rows);
  await mergeAll(d, spaceRecordSet(space), rows, out);
  // Do not rewrite a trained goal. Aborting retains the cursor, staged
  // server choice and local training together for an explicit decision.
  for (const [programId, plans] of changed) {
    const full = await loadProgram(programId, d);
    if (!full) throw new Error('restored goals conflict with an unavailable program');
    for (const plan of plans) {
      if (frozenWeeksFor(plan.exerciseId, full.logs, full.currentWeek).has(plan.week)) {
        throw new Error(`restored goal conflict in week ${plan.week}, set ${plan.setNumber}. review the goal before syncing.`);
      }
    }
  }
  await d.staged.clear();
}

/** Marks every local record as unpushed (joining a different space shares everything here). */
export async function markAllDirty(d: LiftDB): Promise<void> {
  await d.transaction('rw', [...RECORD_KINDS], async () => {
    for (const k of RECORD_KINDS) await d.recordTable(k).toCollection().modify({ dirty: 1 });
  });
}
