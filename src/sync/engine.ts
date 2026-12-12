import { RECORD_KINDS, getSetting, type LiftDB, type RecordKind } from '../db/db';
import { CLIENT_WRITABLE, programOf } from '../domain/kinds';
import type { ID } from '../domain/types';
import { isValidRecord } from '../domain/validate';
import { REFUSED_PREFIX, pendingIn, replicate, type Change, type RecordSet, type Remote } from './replicator';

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

export const spaceRecordSet = (space: ID): RecordSet<RecordKind> => ({ kinds: RECORD_KINDS, cursorKey: cursorKey(space), refusedKey: refusedKey(space), isValid: isValidRecord });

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
export async function syncOnce(d: LiftDB, remote: Remote<RecordKind>, space: ID, opts: { writable?: readonly RecordKind[] } = {}): Promise<SyncResult> {
  const r = await replicate(d, spaceRecordSet(space), remote, opts);
  return { pushed: r.pushed, pulled: r.pulled, refused: r.refused, changedPrograms: changedPrograms(r.changed) };
}

/** Rounds of push and pull in one sync of the space: pulled changes can make more to push (regenerated goals). */
export const MAX_ROUNDS = 3;

export interface SpaceSyncOptions {
  writable?: readonly RecordKind[];
  /**
   * The sync run's follow-up to each round, such as regenerating the programs it changed. It may
   * write the space even while it loads, in one transaction on `d`.
   */
  settle?: (r: SyncResult) => Promise<void>;
}

async function hasSpaceRecords(d: LiftDB): Promise<boolean> {
  for (const k of RECORD_KINDS) if ((await d.recordTable(k).count()) > 0) return true;
  return false;
}

/**
 * Brings the shown space up to date: rounds of syncOnce, each followed by `settle`, until
 * nothing is waiting to go up (at most MAX_ROUNDS).
 *
 * A pull from nothing (no cursor, no space records here) is a first load: the space is loading
 * (SPACE_LOADING, see db.ts) until the first round is done, every page and `settle` included.
 * Until then nothing but this run changes its records. Cut off halfway, it stays loading, and
 * the next sync carries on from the cursor. A catch-up starts again from 0 too, but has a cursor
 * and the space here: it isn't a first load.
 */
export async function syncSpace(d: LiftDB, remote: Remote<RecordKind>, space: ID, opts: SpaceSyncOptions = {}): Promise<void> {
  await d.readLoading();
  if (!d.loadingSpace && (await getSetting(cursorKey(space), d)) === undefined && !(await hasSpaceRecords(d))) await d.startLoading(space);
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const r = await syncOnce(d, remote, space, { writable: opts.writable });
    const settle = opts.settle;
    if (settle) await d.asSyncRun(() => settle(r));
    if (round === 0 && d.loadingSpace) await d.finishLoading();
    if ((await pendingCount(d)) === 0) break;
  }
}

/** Marks every local record as unpushed (joining a different space shares everything here). */
export async function markAllDirty(d: LiftDB): Promise<void> {
  await d.transaction('rw', [...RECORD_KINDS], async () => {
    for (const k of RECORD_KINDS) await d.recordTable(k).toCollection().modify({ dirty: 1 });
  });
}
