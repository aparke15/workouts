import { getSetting, withoutSyncMark, type LiftDB, type SyncMark } from '../db/db';
import { mergeAnswer, mergeVersions } from '../domain/goalMerge';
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
 * pull: everything of the set's kinds the server accepted since our cursor (a server revision,
 *       not a clock) comes down. A remote row replaces ours unless ours has an edit at least as
 *       new that the server doesn't have: not yet pushed, or refused.
 *
 * A set plan's goal set by hand is merged by its own time, whichever row wins (domain/goalMerge.ts).
 * A merged row differs from the server's, so it's marked dirty and goes up next. The server merges
 * too, unless its database is from before goal times: then the phones that know the later goal
 * put it back.
 *
 * The cursor only covers the kinds this app knew when it was saved, so it's stored with them.
 * When an update brings a new kind, the next pull starts over from 0 for a catch-up: rows up to
 * where the cursor was come down again, but only those of the new kinds are stored (see Cursor).
 *
 * A record the server refuses (malformed, or too large) stays on this phone as it is, but stops
 * being sent: it's listed under the set's refusedKey until it's edited (and goes up again) or
 * replaced by a strictly newer copy from the server. The rest of the push lands either way.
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
  /**
   * Rows of `kinds` with rev > `after`, in rev order. Filtered on the server: a page of other
   * kinds only would come back empty and end the pull short.
   */
  pull(after: number, limit: number, kinds: readonly K[]): Promise<RemoteRow<K>[]>;
}

export interface RecordSet<K extends SyncKind> {
  /** Revalidate the destination before dispatch and inside each committing transaction. */
  checkDestination?: () => Promise<void>;
  kinds: readonly K[];
  /** The settings key holding the pull cursor (see Cursor). Never rename one: phones would pull everything again. */
  cursorKey: string;
  /** The settings key listing records the server refused (starts with REFUSED_PREFIX). */
  refusedKey: string;
  /** Whether a record from the server is sane enough to store (see validate.ts). */
  isValid(kind: K, data: unknown): boolean;
  /** Records that go up only after everything else waiting. */
  last?(kind: K, row: BaseRecord): boolean;
  /**
   * Keeps a page from the server aside instead of merging it (a staged pull, see
   * ReplicateOptions.staged), in the transaction that saves the cursor past it.
   */
  stage?(d: LiftDB, rows: readonly RemoteRow<K>[]): Promise<void>;
}

/** A record the server changed here: a pushed record that lost, or a pulled one. */
export interface Change<K extends SyncKind> {
  kind: K;
  data: BaseRecord;
  /** This phone's version before, if it had one. */
  before?: BaseRecord;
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
  /** Only pull: nothing goes up this time. */
  pullOnly?: boolean;
  /**
   * Pulled rows go to RecordSet.stage, not into the tables: nothing on the phone changes until
   * they're merged all at once (mergeRows). The cursor moves on as usual.
   */
  staged?: boolean;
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

export async function readRefused(d: LiftDB, key: string): Promise<Refused[]> {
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

export const PUSH_BATCH = 400;
const PULL_BATCH = 1000;

type Row = BaseRecord & SyncMark;

/** A JSON.stringify replacer that writes every object's keys in sorted order. */
const sortKeys = (_key: string, v: unknown) =>
  v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, (v as Record<string, unknown>)[k]])) : v;

/** Whether two values send the same JSON, whatever their key order (the server's jsonb keeps its own). */
const same = (a: object, b: object) => JSON.stringify(a, sortKeys) === JSON.stringify(b, sortKeys);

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
    await set.checkDestination?.();
    for (const k of kinds) await d.recordTable(k).where('dirty').equals(1).delete();
    await d.settings.delete(set.cursorKey);
  });
}

async function push<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, out: Replicated<K>): Promise<void> {
  const order = (set.last ? [false, true] : [false]).flatMap((last) => set.kinds.map((kind) => ({ kind, last })));
  for (const { kind, last } of order) {
    const table = d.recordTable(kind);
    const keys = await table.where('dirty').equals(1).primaryKeys();
    for (let i = 0; i < keys.length; i += PUSH_BATCH) {
      const rows = (await table.bulkGet(keys.slice(i, i + PUSH_BATCH))).filter((r): r is Row => r !== undefined && r.dirty === 1 && (set.last?.(kind, r) ?? false) === last);
      if (!rows.length) continue;
      await set.checkDestination?.();
      const back = (await remote.push(rows.map((r) => ({ kind, id: r.id, data: withoutSyncMark(r), updated_at: r.updatedAt })))).filter((l) => l.kind === kind);
      const refused = new Map(back.filter((l) => l.refused).map((l) => [l.id, l.refused!]));
      const winners = new Map(back.filter((l) => !l.refused && storable(set, l)).map((l) => [l.id, l]));
      await d.syncWrite(async () => {
        await set.checkDestination?.();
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
            const data = mergeAnswer(kind, w.data, withoutSyncMark(sent));
            await table.put(data === w.data ? withoutSyncMark(data as Row) : { ...data, dirty: 1 });
            out.changed.push({ kind, data, before: sent });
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

/**
 * A record set's pull cursor, as stored under its cursorKey (JSON). `rev` covers only `kinds`,
 * the set's kinds when it was saved: the server sends nothing else, so rows of a kind this app
 * didn't know yet were passed over.
 *
 * A catch-up is under way when `catchUp` is set: the pull went back to 0 because the set gained
 * kinds. Rows up to `until` (where the cursor was) of the `known` kinds are already here, and
 * so is any record this phone has on its refused list, so those are passed over again; the
 * rest are stored as in any pull.
 *
 * A phone from before kinds were stored has a bare number: its kinds aren't known, so it
 * catches up on all of them once (`known` null).
 */
interface Cursor {
  rev: number;
  kinds: readonly string[];
  catchUp?: { until: number; known: readonly string[] | null };
}

/** Where to pull from: the stored cursor, or a catch-up from 0 if the set gained kinds since. */
function startCursor(raw: string | undefined, kinds: readonly string[]): Cursor {
  if (raw === undefined) return { rev: 0, kinds };
  let stored: Partial<Cursor> | number;
  try {
    stored = JSON.parse(raw) as Partial<Cursor> | number;
  } catch {
    return { rev: 0, kinds };
  }
  if (typeof stored === 'number') return Number.isFinite(stored) && stored > 0 ? { rev: 0, kinds, catchUp: { until: stored, known: null } } : { rev: 0, kinds };
  const rev = Number(stored.rev ?? 0);
  const had = stored.kinds ?? [];
  if (kinds.every((k) => had.includes(k))) return { rev, kinds, ...(stored.catchUp ? { catchUp: stored.catchUp } : {}) };
  // New kinds: start over. Mid catch-up, rows up to its `until` of its `known` kinds are still here.
  return { rev: 0, kinds, catchUp: stored.catchUp ?? { until: rev, known: had } };
}

/**
 * Writes rows of one kind from the server, as a pull does: last write wins, but a record changed
 * here that the server doesn't have stays when it's at least as new: one not yet pushed (it goes
 * up next), or one of the `refused` ids (the server's refused records of this kind). Our own echo
 * isn't written again. Whichever stays, a later goal set by hand is merged into it (mergeVersions),
 * and the result goes up next. A refused record is left as it is: merged, it would only be refused
 * again. The server's version of a `preferred` id wins even over a newer one of ours.
 * Returns what was written. Call inside syncWrite.
 */
export async function mergeRows<K extends SyncKind>(d: LiftDB, kind: K, list: readonly RemoteRow<K>[], refused: ReadonlySet<ID>, preferred?: ReadonlySet<ID>): Promise<Change<K>[]> {
  const table = d.recordTable(kind);
  const locals = await table.bulkGet(list.map((r) => r.id));
  const puts: Row[] = [];
  const changes: Change<K>[] = [];
  for (const [i, row] of list.entries()) {
    const local = locals[i];
    let data = row.data;
    if (local) {
      const here = withoutSyncMark(local);
      const waiting = local.dirty === 1 || refused.has(row.id);
      const ours = waiting && local.updatedAt >= row.updated_at && !preferred?.has(row.id);
      const [base, other] = ours ? [here, row.data] : [row.data, here];
      data = refused.has(row.id) ? base : mergeVersions(kind, base, other);
      if (data === here || (!waiting && same(here, data))) continue; // ours stays, or our own echo
    }
    puts.push(data === row.data ? withoutSyncMark(data as Row) : { ...data, dirty: 1 });
    changes.push({ kind, data, before: local });
  }
  if (puts.length) await table.bulkPut(puts);
  return changes;
}

/**
 * Merges rows from the server into `set`'s tables (mergeRows, a kind at a time) and takes any it
 * replaced off the refused list. Call inside syncWrite.
 */
export async function mergeAll<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, rows: readonly RemoteRow<K>[], out: Replicated<K>, preferredPlans?: ReadonlySet<ID>): Promise<void> {
  // A page is read and written a kind at a time. A row at a time costs three trips to the
  // database each, since a put reads the old row again for the dirty hooks (db.ts).
  const byKind = new Map<K, RemoteRow<K>[]>();
  for (const row of rows) {
    const list = byKind.get(row.kind);
    if (list) list.push(row);
    else byKind.set(row.kind, [row]);
  }
  const refused = await readRefused(d, set.refusedKey);
  const replaced = new Map<SyncKind, Set<ID>>();
  for (const kind of set.kinds) {
    const list = byKind.get(kind);
    if (!list) continue;
    const changes = await mergeRows(d, kind, list, new Set(refused.filter((r) => r.kind === kind).map((r) => r.id)), kind === 'setPlans' ? preferredPlans : undefined);
    if (!changes.length) continue;
    out.pulled += changes.length;
    out.changed.push(...changes);
    // A newer copy from the server replaces one it had refused.
    replaced.set(kind, new Set(changes.map((c) => c.data.id)));
  }
  if (replaced.size) await editRefused(d, set.refusedKey, (list) => [...replaced].reduce((l, [kind, ids]) => without(l, kind, ids), list));
}

async function pull<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, out: Replicated<K>, staged = false): Promise<void> {
  let saved = await getSetting(set.cursorKey, d);
  const c = startCursor(saved, set.kinds);
  /**
   * Saves the cursor along with what `write` stores. Returns false, writing nothing, if another
   * tab's pull has moved it since: this one's rows may then be older than what's here, and what
   * replaced them is behind that tab's cursor, so it wouldn't come again.
   */
  const save = (write?: () => Promise<void>) =>
    d.syncWrite(async () => {
      await set.checkDestination?.();
      if ((await getSetting(set.cursorKey, d)) !== saved) return false;
      await write?.();
      saved = JSON.stringify(c);
      await d.settings.put({ key: set.cursorKey, value: saved });
      return true;
    });
  await set.checkDestination?.();
  let next = remote.pull(c.rev, PULL_BATCH, set.kinds);
  for (;;) {
    const rows = await next;
    await set.checkDestination?.();
    if (!rows.length) {
      // Done. A catch-up may not reach its `until` (that row has since changed again): it's over too.
      delete c.catchUp;
      if (JSON.stringify(c) !== saved) await save();
      return;
    }
    // The next page is asked for while this one is written. If it fails, it's thrown when it's
    // awaited; if this write fails first, it's dropped unheard.
    next = remote.pull(rows.reduce((m, r) => Math.max(m, r.rev), c.rev), PULL_BATCH, set.kinds);
    next.catch(() => undefined);
    const inOrder = await save(async () => {
      const refused = c.catchUp ? new Set((await readRefused(d, set.refusedKey)).map((r) => `${r.kind}:${r.id}`)) : undefined;
      const page: RemoteRow<K>[] = [];
      for (const row of rows) {
        c.rev = Math.max(c.rev, row.rev);
        if (!storable(set, row)) continue;
        if (c.catchUp && row.rev <= c.catchUp.until && (c.catchUp.known?.includes(row.kind) || refused!.has(`${row.kind}:${row.id}`))) continue; // already here
        page.push(row);
      }
      if (staged) {
        // Kept aside till it's all in, then merged as here (see ReplicateOptions.staged).
        await set.stage!(d, page);
        out.pulled += page.length;
      } else await mergeAll(d, set, page, out);
      if (c.catchUp && c.rev >= c.catchUp.until) delete c.catchUp;
    });
    // From where the other tab got to.
    if (!inOrder) return pull(d, set, remote, out, staged);
    // Keep going until an empty page: the server may cap pages below PULL_BATCH.
  }
}

/** Pushes this phone's changes to one record set, then pulls everything new. */
export async function replicate<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>, opts: ReplicateOptions<K> = {}): Promise<Replicated<K>> {
  const out: Replicated<K> = { pushed: 0, pulled: 0, refused: 0, changed: [] };
  if (!opts.pullOnly) {
    if (opts.writable) await dropUnwritable(d, set, opts.writable);
    await push(d, set, remote, out);
  }
  await pull(d, set, remote, out, opts.staged);
  return out;
}

/**
 * `remote` with the set's first pull page already asked for, so it can come back while other
 * requests are under way. The next replicate() uses it if its pull asks for that same page and
 * nothing went up before it (the page could then hold older copies of what was pushed); else
 * it's dropped and the pull asks again. A page that fails is thrown only to a pull that uses it.
 */
export async function withFirstPage<K extends SyncKind>(d: LiftDB, set: RecordSet<K>, remote: Remote<K>): Promise<Remote<K>> {
  const after = startCursor(await getSetting(set.cursorKey, d), set.kinds).rev;
  let page: Promise<RemoteRow<K>[]> | undefined = remote.pull(after, PULL_BATCH, set.kinds);
  page.catch(() => undefined);
  return {
    push(rows) {
      if (rows.length) page = undefined;
      return remote.push(rows);
    },
    pull(from, limit, kinds) {
      const early = page;
      page = undefined;
      return early && from === after && limit === PULL_BATCH && same(kinds, set.kinds) ? early : remote.pull(from, limit, kinds);
    },
  };
}
