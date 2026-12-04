import { getSetting, withoutSyncMark, type LiftDB, type SyncMark } from '../db/db';
import type { Kind } from '../domain/kinds';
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
 *
 * A record the server refuses (malformed, or too large) stays on this phone as it is, but stops
 * being sent: it's listed under the set's refusedKey until it's edited (and goes up again) or
 * replaced by a newer copy from the server. The rest of the push lands either way.
 */

/** Any record kind, of either set (domain/kinds.ts). */
export type SyncKind = Kind;

export interface PushRow<K extends SyncKind = SyncKind> {
  kind: K;
  id: ID;
  data: BaseRecord;
  updated_at: number;
}

export interface RemoteRow<K extends SyncKind = SyncKind> extends PushRow<K> {
  rev: number;
  /** Set on a pushed row the server refused, returned as sent: why it wasn't stored. */
  refused?: string;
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
  /** The settings key listing records the server refused (starts with REFUSED_PREFIX). */
  refusedKey: string;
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
  /** Pushed records the server refused this time. */
  refused: number;
  changed: Change<K>[];
}

export interface ReplicateOptions<K extends SyncKind> {
  /**
   * The kinds this phone may write. Local edits to any other kind are dropped and the whole set
   * pulled again, since the server would refuse them and block sync forever.
   */
  writable?: readonly K[];
}

/** A record the server refused, kept on this phone and no longer sent until it changes. */
export interface Refused {
  kind: SyncKind;
  id: ID;
  /** The server's reason: 'invalid' or 'too large'. */
  reason: string;
}

/** Every record set's refusedKey starts with this. */
export const REFUSED_PREFIX = 'sync.refused';

/** A refused record with its local copy (if this phone still has it), for showing the person. */
export interface RefusedRecord extends Refused {
  data?: BaseRecord;
}

async function readRefused(d: LiftDB, key: string): Promise<Refused[]> {
  const raw = await getSetting(key, d);
  return raw ? (JSON.parse(raw) as Refused[]) : [];
}

/** Updates one set's refused list; call inside syncWrite. */
async function editRefused(d: LiftDB, key: string, fn: (list: Refused[]) => Refused[]): Promise<void> {
  const before = await readRefused(d, key);
  const after = fn(before);
  if (same(before, after)) return;
  if (after.length) await d.settings.put({ key, value: JSON.stringify(after) });
  else await d.settings.delete(key);
}

const without = (list: Refused[], kind: SyncKind, ids: Set<ID>) => list.filter((r) => r.kind !== kind || !ids.has(r.id));

/** Every record the server refused, across record sets, with this phone's copy. */
export async function refusedRecords(d: LiftDB): Promise<RefusedRecord[]> {
  const out: RefusedRecord[] = [];
  for (const { value } of await d.settings.where('key').startsWith(REFUSED_PREFIX).toArray()) {
    for (const r of JSON.parse(value) as Refused[]) {
      const data = await d.recordTable(r.kind).get(r.id);
      if (data) out.push({ ...r, data: withoutSyncMark(data) });
    }
  }
  return out;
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
      const back = (await remote.push(rows.map((r) => ({ kind, id: r.id, data: withoutSyncMark(r), updated_at: r.updatedAt })))).filter((l) => l.kind === kind);
      const refused = new Map(back.filter((l) => l.refused).map((l) => [l.id, l.refused!]));
      const winners = new Map(back.filter((l) => !l.refused && storable(set, l)).map((l) => [l.id, l]));
      await d.syncWrite(async () => {
        const settled = new Set<ID>();
        const nowRefused: Refused[] = [];
        for (const sent of rows) {
          const cur = await table.get(sent.id);
          // Edited again while the push was in flight: stays dirty for the next round.
          if (!cur || !same(cur, sent)) continue;
          settled.add(sent.id);
          const reason = refused.get(sent.id);
          const w = winners.get(sent.id);
          if (reason) {
            // Kept as it is here, and not sent again until it's edited.
            await table.update(sent.id, { dirty: undefined });
            nowRefused.push({ kind, id: sent.id, reason });
          } else if (w) {
            await table.put(withoutSyncMark(w.data as Row));
            out.changed.push({ kind, data: w.data });
          } else {
            await table.update(sent.id, { dirty: undefined });
          }
        }
        await editRefused(d, set.refusedKey, (list) => [...without(list, kind, settled), ...nowRefused]);
      });
      out.pushed += rows.length - winners.size - refused.size;
      out.refused += refused.size;
    }
  }
}

async function pull<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, out: Replicated<K>): Promise<void> {
  let cursor = Number((await getSetting(set.cursorKey, d)) ?? 0);
  for (;;) {
    const rows = await remote.pull(cursor, PULL_BATCH);
    if (!rows.length) return;
    await d.syncWrite(async () => {
      const replaced = new Map<SyncKind, Set<ID>>();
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
        // A newer copy from the server replaces one it had refused.
        (replaced.get(row.kind) ?? replaced.set(row.kind, new Set()).get(row.kind)!).add(row.id);
      }
      if (replaced.size) await editRefused(d, set.refusedKey, (list) => [...replaced].reduce((l, [kind, ids]) => without(l, kind, ids), list));
      await d.settings.put({ key: set.cursorKey, value: String(cursor) });
    });
    // Keep going until an empty page: the server may cap pages below PULL_BATCH.
  }
}

/** Pushes this phone's changes to one record set, then pulls everything new. */
export async function replicate<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, opts: ReplicateOptions<K> = {}): Promise<Replicated<K>> {
  const out: Replicated<K> = { pushed: 0, pulled: 0, refused: 0, changed: [] };
  if (opts.writable) await dropUnwritable(d, set, opts.writable);
  await push(d, set, remote, out);
  await pull(d, set, remote, out);
  return out;
}
