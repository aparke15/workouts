import { RECORD_KINDS, type LiftDB, type RecordKind } from '../db/db';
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

/** What a client may write to a trainer's space (the server refuses anything else). */
// Exercises: a client can add a set (per-week set counts live on the exercise) or an exercise mid-workout.
// Programs: only a longer length, when adding cycles (the server keeps the rest). States: freely.
export const CLIENT_WRITABLE: readonly RecordKind[] = ['setLogs', 'setPlans', 'workouts', 'exercises', 'programs', 'programStates'];

export const pendingCount = (d: LiftDB): Promise<number> => pendingIn(d, RECORD_KINDS);

/**
 * The programs whose goals may need regenerating. Plan-only changes don't: the sender already
 * regenerated.
 */
export function changedPrograms(changes: Change<RecordKind>[]): Set<ID> {
  const out = new Set<ID>();
  for (const { kind, data } of changes) {
    if (kind === 'setPlans' || kind === 'workouts') continue;
    const p = kind === 'programs' ? data.id : (data as { programId?: ID }).programId;
    if (p) out.add(p);
  }
  return out;
}

/** Syncs one space. `remote` is bound to the same space. */
export async function syncOnce(d: LiftDB, remote: Remote<RecordKind>, space: ID, opts: { writable?: readonly RecordKind[] } = {}): Promise<SyncResult> {
  const r = await replicate(d, spaceRecordSet(space), remote, opts);
  return { pushed: r.pushed, pulled: r.pulled, refused: r.refused, changedPrograms: changedPrograms(r.changed) };
}

/** Marks every local record as unpushed (joining a different space shares everything here). */
export async function markAllDirty(d: LiftDB): Promise<void> {
  await d.transaction('rw', [...RECORD_KINDS], async () => {
    for (const k of RECORD_KINDS) await d.recordTable(k).toCollection().modify({ dirty: 1 });
  });
}

/** Empties this device's programs and logs (to load another space, or on sign-out). */
export async function clearLocalRecords(d: LiftDB): Promise<void> {
  await d.syncWrite(async () => {
    for (const k of RECORD_KINDS) await d.recordTable(k).clear();
    await d.settings.where('key').startsWith('sync.cursor:').delete();
    await d.settings.where('key').startsWith(refusedKey('')).delete();
  });
}
