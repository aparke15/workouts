import { RECORD_KINDS, getSetting, withoutSyncMark, type LiftDB, type RecordKind, type SyncMark } from '../db/db';
import type { BaseRecord, ID } from '../domain/types';
import { isValidRecord } from '../domain/validate';

/*
 * Sync core: per-record last-write-wins between this device's IndexedDB and a shared space.
 *
 * push: every record marked dirty goes up. The server keeps whichever version has the newer
 *       updatedAt and sends back the winner for any record we lost, which we then adopt.
 * pull: everything the server accepted since our cursor (a server revision, not a clock)
 *       comes down. A remote row replaces ours unless ours has an unpushed edit at least as new.
 */

export interface PushRow {
  kind: RecordKind;
  id: ID;
  data: BaseRecord;
  updated_at: number;
}

export interface RemoteRow extends PushRow {
  rev: number;
}

export interface Remote {
  /** Upserts last-write-wins. Returns the stored winner for every row that lost. */
  push(space: ID, rows: PushRow[]): Promise<RemoteRow[]>;
  /** Rows with rev > `after`, in rev order. */
  pull(space: ID, after: number, limit: number): Promise<RemoteRow[]>;
}

export interface SyncResult {
  pushed: number;
  pulled: number;
  /** Programs whose structure or logs changed remotely (their goals may need regenerating). */
  changedPrograms: Set<ID>;
}

const PUSH_BATCH = 400;
const PULL_BATCH = 1000;

export const cursorKey = (space: ID) => `sync.cursor:${space}`;

type Row = BaseRecord & SyncMark & { programId?: ID };

const same = (a: object, b: object) => JSON.stringify(a) === JSON.stringify(b);

function programOf(kind: RecordKind, data: Row): ID | undefined {
  return kind === 'programs' ? data.id : data.programId;
}

/** A remote row we'll store: a known kind, its own id, and sane values (see validate.ts). */
function isRecord(row: RemoteRow): boolean {
  const d = row.data as Partial<BaseRecord> | null;
  return (RECORD_KINDS as readonly string[]).includes(row.kind) && !!d && d.id === row.id && isValidRecord(row.kind, d);
}

/** Note a remote change. Plan-only changes don't need a regenerate: the sender already did it. */
function noteChange(out: SyncResult, kind: RecordKind, data: Row) {
  const p = programOf(kind, data);
  if (p && kind !== 'setPlans' && kind !== 'workouts') out.changedPrograms.add(p);
}

export async function pendingCount(d: LiftDB): Promise<number> {
  let n = 0;
  for (const k of RECORD_KINDS) n += await d.recordTable(k).where('dirty').equals(1).count();
  return n;
}

async function push(d: LiftDB, remote: Remote, space: ID, out: SyncResult): Promise<void> {
  for (const kind of RECORD_KINDS) {
    const table = d.recordTable(kind);
    const keys = await table.where('dirty').equals(1).primaryKeys();
    for (let i = 0; i < keys.length; i += PUSH_BATCH) {
      const rows = (await table.bulkGet(keys.slice(i, i + PUSH_BATCH))).filter((r): r is Row => r !== undefined && r.dirty === 1);
      if (!rows.length) continue;
      const lost = await remote.push(
        space,
        rows.map((r) => ({ kind, id: r.id, data: withoutSyncMark(r), updated_at: r.updatedAt })),
      );
      const winners = new Map(lost.filter((l) => l.kind === kind && isRecord(l)).map((l) => [l.id, l]));
      await d.syncWrite(async () => {
        for (const sent of rows) {
          const cur = await table.get(sent.id);
          // Edited again while the push was in flight: stays dirty for the next round.
          if (!cur || !same(cur, sent)) continue;
          const w = winners.get(sent.id);
          if (w) {
            await table.put(withoutSyncMark(w.data as Row));
            noteChange(out, kind, w.data);
          } else {
            await table.update(sent.id, { dirty: undefined });
          }
        }
      });
      out.pushed += rows.length - winners.size;
    }
  }
}

async function pull(d: LiftDB, remote: Remote, space: ID, out: SyncResult): Promise<void> {
  let cursor = Number((await getSetting(cursorKey(space), d)) ?? 0);
  for (;;) {
    const rows = await remote.pull(space, cursor, PULL_BATCH);
    if (!rows.length) return;
    await d.syncWrite(async () => {
      for (const row of rows) {
        cursor = Math.max(cursor, row.rev);
        if (!isRecord(row)) continue;
        const table = d.recordTable(row.kind);
        const local = await table.get(row.id);
        if (local?.dirty === 1 && local.updatedAt >= row.updated_at) continue; // ours goes up next push
        if (local && local.dirty !== 1 && same(withoutSyncMark(local), row.data)) continue; // our own echo
        await table.put(withoutSyncMark(row.data as Row));
        out.pulled++;
        noteChange(out, row.kind, row.data);
      }
      await d.settings.put({ key: cursorKey(space), value: String(cursor) });
    });
    // Keep going until an empty page: the server may cap pages below PULL_BATCH.
  }
}

/** What a client may write to a trainer's space (the server refuses anything else). */
// Exercises: a client can add a set (per-week set counts live on the exercise) or an exercise mid-workout.
// Programs: only a longer length, when adding cycles (the server keeps the rest). States: freely.
export const CLIENT_WRITABLE: readonly RecordKind[] = ['setLogs', 'setPlans', 'workouts', 'exercises', 'programs', 'programStates'];

/**
 * Local edits this device isn't allowed to push would block sync forever. Drop them and pull
 * the whole space again, so this device goes back to the trainer's version.
 */
async function dropUnwritable(d: LiftDB, space: ID, writable: readonly RecordKind[]): Promise<void> {
  const kinds = RECORD_KINDS.filter((k) => !writable.includes(k));
  const counts = await Promise.all(kinds.map((k) => d.recordTable(k).where('dirty').equals(1).count()));
  if (counts.every((n) => n === 0)) return;
  await d.syncWrite(async () => {
    for (const k of kinds) await d.recordTable(k).where('dirty').equals(1).delete();
    await d.settings.delete(cursorKey(space));
  });
}

export async function syncOnce(d: LiftDB, remote: Remote, space: ID, opts: { writable?: readonly RecordKind[] } = {}): Promise<SyncResult> {
  const out: SyncResult = { pushed: 0, pulled: 0, changedPrograms: new Set() };
  if (opts.writable) await dropUnwritable(d, space, opts.writable);
  await push(d, remote, space, out);
  await pull(d, remote, space, out);
  return out;
}

/** Marks every local record as unpushed (joining a different space shares everything here). */
export async function markAllDirty(d: LiftDB): Promise<void> {
  await d.transaction('rw', [...RECORD_KINDS], async () => {
    for (const k of RECORD_KINDS) await d.recordTable(k).toCollection().modify({ dirty: 1 });
  });
}

/** Drops every local record so the next pull rebuilds this device from the space. */
/** Empties this device's programs and logs (to load another space, or on sign-out). */
export async function clearLocalRecords(d: LiftDB): Promise<void> {
  await d.syncWrite(async () => {
    for (const k of RECORD_KINDS) await d.recordTable(k).clear();
    await d.settings.where('key').startsWith('sync.cursor:').delete();
  });
}
