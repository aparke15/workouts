import { getSetting, withoutSyncMark, type AccountKind, type LiftDB, type RecordKind, type SyncMark } from '../db/db';
import type { BaseRecord, ID } from '../domain/types';

/*
 * The replicator: keeps one record set (space records or account records, see GLOSSARY.md) the
 * same on this phone and the server, last write wins per record. It doesn't know which set it's
 * syncing: the caller hands it the set's kinds, cursor key and validator, and a remote already
 * bound to one space or to the account.
 *
 * push: every record marked dirty goes up. The server keeps whichever version has the newer
 *       updatedAt and sends back the winner for any record we lost, which we then adopt.
 * pull: everything the server accepted since our cursor (a server revision, not a clock)
 *       comes down. A remote row replaces ours unless ours has an unpushed edit at least as new.
 */

export type SyncKind = RecordKind | AccountKind;

export interface PushRow<K extends SyncKind = SyncKind> {
  kind: K;
  id: ID;
  data: BaseRecord;
  updated_at: number;
}

export interface RemoteRow<K extends SyncKind = SyncKind> extends PushRow<K> {
  rev: number;
}

/** The server, for one space or for the account. */
export interface Remote<K extends SyncKind = SyncKind> {
  /** Upserts last-write-wins. Returns the stored winner for every row that lost. */
  push(rows: PushRow<K>[]): Promise<RemoteRow<K>[]>;
  /** Rows with rev > `after`, in rev order. */
  pull(after: number, limit: number): Promise<RemoteRow<K>[]>;
}

export interface RecordSet<K extends SyncKind> {
  kinds: readonly K[];
  /** The settings key holding the pull cursor. Never rename one: phones would pull everything again. */
  cursorKey: string;
  /** Whether a record from the server is sane enough to store (see validate.ts). */
  isValid(kind: K, data: unknown): boolean;
}

/** A record the server changed here: a pushed record that lost, or a pulled one. */
export interface Change<K extends SyncKind> {
  kind: K;
  data: BaseRecord;
}

export interface Replicated<K extends SyncKind> {
  pushed: number;
  pulled: number;
  changed: Change<K>[];
}

export interface ReplicateOptions<K extends SyncKind> {
  /**
   * The kinds this phone may write. Local edits to any other kind are dropped and the whole set
   * pulled again, since the server would refuse them and block sync forever.
   */
  writable?: readonly K[];
}

const PUSH_BATCH = 400;
const PULL_BATCH = 1000;

type Row = BaseRecord & SyncMark;

const same = (a: object, b: object) => JSON.stringify(a) === JSON.stringify(b);

/** A remote row we'll store: a known kind, its own id, and sane values. */
function storable<K extends SyncKind>(set: RecordSet<K>, row: RemoteRow<K>): boolean {
  const d = row.data as Partial<BaseRecord> | null;
  return (set.kinds as readonly string[]).includes(row.kind) && !!d && d.id === row.id && set.isValid(row.kind, d);
}

export async function pendingIn(d: LiftDB, kinds: readonly SyncKind[]): Promise<number> {
  let n = 0;
  for (const k of kinds) n += await d.recordTable(k).where('dirty').equals(1).count();
  return n;
}

async function dropUnwritable<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, writable: readonly K[]): Promise<void> {
  const kinds = set.kinds.filter((k) => !writable.includes(k));
  if ((await pendingIn(d, kinds)) === 0) return;
  await d.syncWrite(async () => {
    for (const k of kinds) await d.recordTable(k).where('dirty').equals(1).delete();
    await d.settings.delete(set.cursorKey);
  });
}

async function push<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, out: Replicated<K>): Promise<void> {
  for (const kind of set.kinds) {
    const table = d.recordTable(kind);
    const keys = await table.where('dirty').equals(1).primaryKeys();
    for (let i = 0; i < keys.length; i += PUSH_BATCH) {
      const rows = (await table.bulkGet(keys.slice(i, i + PUSH_BATCH))).filter((r): r is Row => r !== undefined && r.dirty === 1);
      if (!rows.length) continue;
      const lost = await remote.push(rows.map((r) => ({ kind, id: r.id, data: withoutSyncMark(r), updated_at: r.updatedAt })));
      const winners = new Map(lost.filter((l) => l.kind === kind && storable(set, l)).map((l) => [l.id, l]));
      await d.syncWrite(async () => {
        for (const sent of rows) {
          const cur = await table.get(sent.id);
          // Edited again while the push was in flight: stays dirty for the next round.
          if (!cur || !same(cur, sent)) continue;
          const w = winners.get(sent.id);
          if (w) {
            await table.put(withoutSyncMark(w.data as Row));
            out.changed.push({ kind, data: w.data });
          } else {
            await table.update(sent.id, { dirty: undefined });
          }
        }
      });
      out.pushed += rows.length - winners.size;
    }
  }
}

async function pull<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, out: Replicated<K>): Promise<void> {
  let cursor = Number((await getSetting(set.cursorKey, d)) ?? 0);
  for (;;) {
    const rows = await remote.pull(cursor, PULL_BATCH);
    if (!rows.length) return;
    await d.syncWrite(async () => {
      for (const row of rows) {
        cursor = Math.max(cursor, row.rev);
        if (!storable(set, row)) continue;
        const table = d.recordTable(row.kind);
        const local = await table.get(row.id);
        if (local?.dirty === 1 && local.updatedAt >= row.updated_at) continue; // ours goes up next push
        if (local && local.dirty !== 1 && same(withoutSyncMark(local), row.data)) continue; // our own echo
        await table.put(withoutSyncMark(row.data as Row));
        out.pulled++;
        out.changed.push({ kind: row.kind, data: row.data });
      }
      await d.settings.put({ key: set.cursorKey, value: String(cursor) });
    });
    // Keep going until an empty page: the server may cap pages below PULL_BATCH.
  }
}

/** Pushes this phone's changes to one record set, then pulls everything new. */
export async function replicate<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, opts: ReplicateOptions<K> = {}): Promise<Replicated<K>> {
  const out: Replicated<K> = { pushed: 0, pulled: 0, changed: [] };
  if (opts.writable) await dropUnwritable(d, set, opts.writable);
  await push(d, set, remote, out);
  await pull(d, set, remote, out);
  return out;
}
