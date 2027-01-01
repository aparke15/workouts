import { mergeVersions } from './goalMerge';
import { ACCOUNT_KINDS, KINDS, RECORD_KINDS, STRUCTURE_KINDS, TRAINED_KINDS, programOf, type AccountKind, type Kind, type RecordKind } from './kinds';
import { ONE_OFFS_ID } from './oneOff';
import type { BaseRecord, ID } from './types';
import { isValidAccountRecord, isValidRecord } from './validate';

/*
 * Backups: one file with everything a person owns, restored by merging record by record (see
 * docs/specs/phase-24-data-safety.md). Pure: no I/O.
 *
 * The file is keyed by record kind (kinds.ts), so a kind added later is backed up and restored
 * with no change here.
 */

export const BACKUP_FORMAT = 'liftlog-backup';
export const BACKUP_VERSION = 1;

/** Rows by kind, exactly as stored (no sync bookkeeping), deletion markers included. */
export type KindRows<K extends Kind> = Partial<Record<K, BaseRecord[]>>;

/** Which space a section is: `id` null for a phone without sync (or not in a space yet). */
export interface BackupSpaceInfo {
  id: ID | null;
  name: string;
  /** The person's role in it. A client's section holds only their own training (clientTraining). */
  role: 'trainer' | 'client';
  personal: boolean;
}

export interface BackupSpace extends BackupSpaceInfo {
  records: KindRows<RecordKind>;
}

export interface Backup {
  format: typeof BACKUP_FORMAT;
  version: typeof BACKUP_VERSION;
  exportedAt: string;
  /** `phone`: made from this phone alone (no sync, or offline), so it may hold only the shown space. */
  source: 'server' | 'phone';
  spaces: BackupSpace[];
  account: KindRows<AccountKind>;
}

/** A phone without sync: one section. */
export const PHONE_SPACE: BackupSpaceInfo = { id: null, name: 'this phone', role: 'trainer', personal: true };

const byId = (a: BaseRecord, b: BaseRecord) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);

/** Every kind of the set, in kinds.ts order, rows by id. */
function ordered<K extends Kind>(kinds: readonly K[], rows: KindRows<K>): KindRows<K> {
  const out: KindRows<K> = {};
  for (const k of kinds) out[k] = [...(rows[k] ?? [])].sort(byId);
  return out;
}

export function buildBackup(input: { source: Backup['source']; at: number; spaces: { info: BackupSpaceInfo; rows: KindRows<RecordKind> }[]; account: KindRows<AccountKind> }): Backup {
  return {
    format: BACKUP_FORMAT,
    version: BACKUP_VERSION,
    exportedAt: new Date(input.at).toISOString(),
    source: input.source,
    spaces: input.spaces.map(({ info, rows }) => ({ id: info.id, name: info.name, role: info.role, personal: info.personal, records: ordered(RECORD_KINDS, rows) })),
    account: ordered(ACCOUNT_KINDS, input.account),
  };
}

/**
 * The server's rows with this phone's unpushed changes laid over: a phone row that's waiting to
 * sync (`pending` holds `kind:id`), or that the server refused, replaces the server's when it's
 * at least as new; otherwise the server's stands. Either keeps the later goal set by hand (the
 * same rule as a pull, replicator.ts).
 */
export function overlay<K extends Kind>(server: KindRows<K>, phone: KindRows<K>, pending: ReadonlySet<string>): KindRows<K> {
  const out: KindRows<K> = {};
  const kinds = new Set([...Object.keys(server), ...Object.keys(phone)] as K[]);
  for (const k of kinds) {
    const rows = new Map((server[k] ?? []).map((r) => [r.id, r]));
    for (const r of phone[k] ?? []) {
      if (!pending.has(`${k}:${r.id}`)) continue;
      const theirs = rows.get(r.id);
      rows.set(r.id, !theirs ? r : r.updatedAt >= theirs.updatedAt ? mergeVersions(k, r, theirs) : mergeVersions(k, theirs, r));
    }
    out[k] = [...rows.values()];
  }
  return out;
}

/**
 * A client's own training in their trainer's space (see the spec's "a client's section"): every
 * row that isn't program structure (logs, workouts, notes, program states, and any kind added
 * later), the one-off workouts, and the structure of each program they trained in (one with a
 * set log, workout or note), so a log's exercise and goal are in the file. The trainer's other
 * programs stay out: they're the trainer's.
 */
export function clientTraining(rows: KindRows<RecordKind>): KindRows<RecordKind> {
  const trained = new Set<ID>([ONE_OFFS_ID]);
  for (const k of TRAINED_KINDS) for (const r of rows[k] ?? []) {
    const p = programOf(k, r);
    if (p) trained.add(p);
  }
  const out: KindRows<RecordKind> = {};
  for (const k of Object.keys(rows) as RecordKind[]) {
    const list = rows[k] ?? [];
    out[k] = STRUCTURE_KINDS.includes(k) ? list.filter((r) => trained.has(programOf(k, r) ?? '')) : list;
  }
  return out;
}

const live = (rows: BaseRecord[] | undefined) => (rows ?? []).filter((r) => r.deletedAt === undefined || r.deletedAt === null);

/** What a section is called in the summary. No emails go in a file, so a trainer is "your trainer". */
export function sectionLabel(s: BackupSpaceInfo): string {
  if (s.id === null) return s.name;
  if (s.role === 'client') return 'training with your trainer';
  return s.personal ? 'my programs' : `${s.name} (client)`;
}

const n = (count: number, one: string, many = `${one}s`) => `${count.toLocaleString('en-US')} ${count === 1 ? one : many}`;

/** One line per section and one for the account: `my programs: 6 programs, 1,240 sets`, `210 weigh-ins, 4 timers`. */
export function summarize(b: Backup): string[] {
  const lines = b.spaces.map((s) => {
    const programs = live(s.records.programs).filter((p) => p.id !== ONE_OFFS_ID).length;
    const sets = live(s.records.setLogs).filter((l) => (l as { done?: boolean }).done).length;
    return `${sectionLabel(s)}: ${n(programs, 'program')}, ${n(sets, 'set')}`;
  });
  lines.push(`${n(live(b.account.bodyEntries).length, 'weigh-in')}, ${n(live(b.account.timers).length, 'timer')}`);
  return lines;
}

/** How many rows a backup holds, across sections and the account. */
export const rowCount = (rows: KindRows<Kind>): number => Object.values(rows).reduce((t, list) => t + (list?.length ?? 0), 0);

/** The file's name: `workout-guy-backup-2026-12-07.json`, by local date. */
export function backupFileName(at: number): string {
  const d = new Date(at);
  const pad = (x: number) => String(x).padStart(2, '0');
  return `workout-guy-backup-${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}.json`;
}

const DAY = 86400_000;

/** Calendar days from `then` to `now`, in local time (0 = the same day). */
function daysBetween(then: number, now: number): number {
  const a = new Date(then);
  const b = new Date(now);
  return Math.round((Date.UTC(b.getFullYear(), b.getMonth(), b.getDate()) - Date.UTC(a.getFullYear(), a.getMonth(), a.getDate())) / DAY);
}

/** The nudge shows when nothing has left this phone for this long. */
export const NUDGE_AFTER_MS = 30 * DAY;
/** "later" hides it for this long. */
export const SNOOZE_MS = 7 * DAY;

export interface NudgeFacts {
  /** A build with sync: a sync counts as data leaving the phone. */
  syncOn: boolean;
  lastSyncedAt?: number;
  lastExportAt?: number;
  /** When the oldest data on this phone was made; undefined when there's none. */
  firstDataAt?: number;
  snoozedUntil?: number;
  workoutInProgress: boolean;
  now: number;
}

/**
 * Whether to nudge a backup on the workout tab: there's data, no workout in progress, not
 * snoozed, and nothing has left the phone (a backup, or with sync a sync) for 30 days, counting
 * from the oldest data if it never has.
 */
export function backupNudge(s: NudgeFacts): boolean {
  if (s.firstDataAt === undefined || s.workoutInProgress) return false;
  if (s.snoozedUntil !== undefined && s.now < s.snoozedUntil) return false;
  const last = Math.max(s.lastExportAt ?? 0, s.syncOn ? (s.lastSyncedAt ?? 0) : 0, s.firstDataAt);
  return s.now - last >= NUDGE_AFTER_MS;
}

/** "today 2:14 pm", "yesterday 9:03 am", "dec 1", "dec 1, 2025". */
export function whenSynced(at: number, now: number): string {
  const d = new Date(at);
  const days = daysBetween(at, now);
  const time = d.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' }).toLowerCase();
  if (days === 0) return `today ${time}`;
  if (days === 1) return `yesterday ${time}`;
  const sameYear = d.getFullYear() === new Date(now).getFullYear();
  return d.toLocaleDateString('en-US', sameYear ? { month: 'short', day: 'numeric' } : { month: 'short', day: 'numeric', year: 'numeric' }).toLowerCase();
}

/** "today", "yesterday", "12 days ago". */
export function daysAgo(at: number, now: number): string {
  const days = Math.max(0, daysBetween(at, now));
  return days === 0 ? 'today' : days === 1 ? 'yesterday' : `${days} days ago`;
}

export interface StorageFacts {
  /** False in a build without sync, or signed out: everything is on this phone only. */
  syncOn: boolean;
  lastSyncedAt?: number;
  /** Records changed here and not yet pushed. */
  waiting: number;
  /** The shown space's first load isn't done (see Loading in db/db.ts): something is still to come down. */
  loading?: boolean;
  /** Records the server refused. */
  refused: number;
  lastExportAt?: number;
  now: number;
}

/** One part of the storage line; `bad` ones are shown in the warning color. */
export interface StoragePart {
  text: string;
  bad?: boolean;
  /** The refused-records part, which links to their list. */
  refused?: true;
}

/**
 * The account screen's storage line, in parts: `last synced today 2:14 pm · 3 waiting · 1
 * couldn't sync · backed up 12 days ago`, with `still loading this space` until its first load is done. Parts that don't apply drop out; with no sync it's
 * `kept on this phone only · backed up never`.
 */
export function storageLine(f: StorageFacts): StoragePart[] {
  const backup: StoragePart = { text: f.lastExportAt ? `backed up ${daysAgo(f.lastExportAt, f.now)}` : 'backed up never' };
  if (!f.syncOn) return [{ text: 'kept on this phone only' }, backup];
  const out: StoragePart[] = [];
  if (f.lastSyncedAt) out.push({ text: `last synced ${whenSynced(f.lastSyncedAt, f.now)}` });
  // "nothing waiting" means all synced: not while the space is still coming down.
  if (f.loading) out.push({ text: 'still loading this space' });
  if (f.waiting > 0 || !f.loading) out.push({ text: f.waiting > 0 ? `${f.waiting} waiting` : 'nothing waiting' });
  if (f.refused > 0) out.push({ text: `${f.refused} couldn't sync`, bad: true, refused: true });
  out.push(backup);
  return out;
}

// ---------- restore ----------

/** A file that can't be restored at all, with a message for the person. */
export class BackupError extends Error {}

export const MAX_FILE_BYTES = 64 * 1024 * 1024;
/** The server's caps (supabase/schema.sql push_records, push_account_records): a row over them would only be refused. */
export const MAX_SPACE_ROWS = 100_000;
export const MAX_ACCOUNT_ROWS = 20_000;
export const MAX_SPACE_ROW_BYTES = 100_000;
export const MAX_ACCOUNT_ROW_BYTES = 10_000;
/** The server takes a row up to an hour ahead of its clock; one further ahead would win every later conflict. */
export const MAX_AHEAD_MS = 3600_000;

/** Rows left out of a file that can otherwise be restored. */
export interface SkipCounts {
  /** Of a kind this version doesn't know (from a newer app). */
  unknownKind: number;
  /** Malformed, or with values out of range. */
  invalid: number;
  /** Larger than the server stores. */
  tooLarge: number;
  /** Dated more than an hour ahead. */
  future: number;
}

const NOT_A_BACKUP = "this isn't a workout guy backup";
const isObj = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v);
const own = (o: object, k: string) => Object.prototype.hasOwnProperty.call(o, k);
const bytes = (v: unknown) => new TextEncoder().encode(JSON.stringify(v)).length;

/** Whether a parsed file says it's a backup (of any version). */
export const isBackupFile = (raw: unknown): boolean => isObj(raw) && raw['format'] === BACKUP_FORMAT;

/** Says what the file is, if it's another kind of workout guy file. */
export function notABackup(raw: unknown): string {
  return isObj(raw) && raw['format'] === 'liftlog' ? "that's one program's export: add it from programs → import file" : NOT_A_BACKUP;
}

/**
 * Checks one record set's rows: each through the same validator as a synced record (validate.ts),
 * with the server's size, date and count limits. Rows it can't store are counted and left out; a
 * repeated id, or a list that isn't one, refuses the file.
 */
function parseRows<K extends Kind>(
  raw: unknown,
  kinds: readonly K[],
  isValid: (k: K, d: unknown) => boolean,
  limits: { rows: number; bytes: number },
  now: number,
  skipped: SkipCounts,
): KindRows<K> {
  if (!isObj(raw)) throw new BackupError(NOT_A_BACKUP);
  const out: KindRows<K> = {};
  let total = 0;
  for (const key of Object.keys(raw)) {
    const list = raw[key];
    if (!Array.isArray(list)) throw new BackupError('this backup is damaged: it has a list that isn\'t one');
    total += list.length;
    if (total > limits.rows) throw new BackupError(`this backup has more than ${limits.rows.toLocaleString('en-US')} records in one place, more than the app can store`);
    if (!(kinds as readonly string[]).includes(key)) {
      skipped.unknownKind += list.length;
      continue;
    }
    const k = key as K;
    const seen = new Set<unknown>();
    const rows: BaseRecord[] = [];
    for (const r of list) {
      const id = isObj(r) ? r['id'] : undefined;
      if (id !== undefined) {
        if (seen.has(id)) throw new BackupError('this backup is damaged: a record appears twice');
        seen.add(id);
      }
      if (!isValid(k, r)) skipped.invalid++;
      else if (bytes(r) > limits.bytes) skipped.tooLarge++;
      else if ((r as BaseRecord).updatedAt > now + MAX_AHEAD_MS) skipped.future++;
      // A copy, so nothing parsed is shared with anything else.
      else rows.push({ ...(r as BaseRecord) });
    }
    out[k] = rows;
  }
  return out;
}

/**
 * Reads a backup file (already JSON-parsed). Throws BackupError for one that can't be restored
 * at all: not a backup, from a newer version, damaged, or over the caps. Rows it can't store are
 * left out and counted in `skipped`. `now` is this phone's clock, for the future-date check.
 */
export function parseBackup(raw: unknown, now: number): { backup: Backup; skipped: SkipCounts } {
  if (!isObj(raw) || raw['format'] !== BACKUP_FORMAT) throw new BackupError(notABackup(raw));
  const v = raw['version'];
  if (typeof v !== 'number' || !Number.isInteger(v) || v < 1) throw new BackupError(NOT_A_BACKUP);
  if (v > BACKUP_VERSION) throw new BackupError('this file is from a newer version of the app: reopen it to update, then try again');
  const spaces = raw['spaces'];
  if (!Array.isArray(spaces) || !isObj(raw['account'])) throw new BackupError(NOT_A_BACKUP);
  const skipped: SkipCounts = { unknownKind: 0, invalid: 0, tooLarge: 0, future: 0 };
  const sections: BackupSpace[] = spaces.map((s: unknown) => {
    if (!isObj(s)) throw new BackupError(NOT_A_BACKUP);
    const { id, name, role, personal } = s;
    const okId = id === null || (typeof id === 'string' && id.length > 0 && id.length <= 100);
    if (!okId || typeof name !== 'string' || name.length > 200 || (role !== 'trainer' && role !== 'client') || typeof personal !== 'boolean' || !own(s, 'records')) {
      throw new BackupError(NOT_A_BACKUP);
    }
    const records = parseRows(s['records'], RECORD_KINDS, isValidRecord, { rows: MAX_SPACE_ROWS, bytes: MAX_SPACE_ROW_BYTES }, now, skipped);
    return { id, name, role, personal, records };
  });
  const account = parseRows(raw['account'], ACCOUNT_KINDS, isValidAccountRecord, { rows: MAX_ACCOUNT_ROWS, bytes: MAX_ACCOUNT_ROW_BYTES }, now, skipped);
  const exportedAt = typeof raw['exportedAt'] === 'string' ? raw['exportedAt'] : '';
  const source = raw['source'] === 'server' ? 'server' : 'phone';
  return { backup: { format: BACKUP_FORMAT, version: BACKUP_VERSION, exportedAt, source, spaces: sections, account }, skipped };
}

/** The space a restore would merge into: the one this phone shows. */
export interface RestoreContext {
  /** False without sync, or signed out: everything restores to this phone. */
  syncOn: boolean;
  shown?: BackupSpaceInfo & { id: ID };
}

export type RestoreTarget = { ok: true; asClient: boolean } | { ok: false; why: string };

/**
 * Whether a section can be restored here. A restore merges into the space this phone shows, so
 * a section for another space asks to switch first (v1). Your own programs can go into a new
 * account's own space (both personal). A client's section only goes back into that same space,
 * and only with what a client may push (`asClient`, see clientMayPush).
 */
export function restoreTarget(section: BackupSpaceInfo, ctx: RestoreContext): RestoreTarget {
  if (!ctx.syncOn) return { ok: true, asClient: false };
  const shown = ctx.shown;
  // Not in a space yet (a new account): your own programs go onto this phone, and the next sync
  // takes them to your own space, as with programs made before the first sync.
  if (!shown) return section.personal && section.role === 'trainer' ? { ok: true, asClient: false } : { ok: false, why: 'switch to it first: this phone isn’t showing any programs yet' };
  if (section.role === 'client') {
    if (shown.role === 'client' && section.id === shown.id) return { ok: true, asClient: true };
    return { ok: false, why: 'switch to your trainer’s space to restore it' };
  }
  if (shown.role === 'client') return { ok: false, why: 'you’re the client here: switch to your own programs to restore it' };
  if (section.id === shown.id || (section.personal && shown.personal)) return { ok: true, asClient: false };
  return { ok: false, why: `switch to ${sectionLabel(section)} to restore it` };
}

/**
 * What a client's restored backup may put back into their trainer's space: their training (every
 * kind a client may write that isn't program structure), and the one-off workouts' structure. The
 * trainer's program structure, set plans included, is the trainer's to change; goals come back
 * from the restored logs (RestorePlan.programs).
 *
 * A rule for restoring, stricter than what the server lets a client push (supabase/schema.sql
 * push_records), which also lets a client add an exercise to any program or lengthen it.
 */
export function clientMayPush(kind: RecordKind, row: BaseRecord): boolean {
  if (KINDS[kind].role === 'structure') return programOf(kind, row) === ONE_OFFS_ID;
  return KINDS[kind].clientWritable;
}

export interface RestoreCounts {
  added: number;
  updated: number;
  /** Newer here: kept. */
  keptNewer: number;
  /** The same here: nothing to do. */
  same: number;
  /** Puts that delete a record here (a deletion marker newer than ours). */
  deleted: number;
  /** In a client's section, the trainer's program structure: not restored. */
  trainers: number;
}

export interface RestorePlan {
  put: { kind: Kind; row: BaseRecord }[];
  space: RestoreCounts;
  account: RestoreCounts;
  /** Programs whose rows change, so their goals can be worked out again. */
  programs: Set<ID>;
}

const zero = (): RestoreCounts => ({ added: 0, updated: 0, keptNewer: 0, same: 0, deleted: 0, trainers: 0 });
const isDeleted = (r: BaseRecord | undefined) => r?.deletedAt !== undefined && r?.deletedAt !== null;

/**
 * The merge, record by record, last write wins (as in a sync): a row only in the file is added;
 * one newer in the file replaces ours; one newer or the same here is kept. A set plan keeps the
 * goal set by hand last, from either (goalMerge.ts), so an older file can't undo a later goal.
 * Nothing is deleted for being missing from the file. `local` looks up this phone's copy.
 */
export function planRestore(
  local: (kind: Kind, id: ID) => BaseRecord | undefined,
  section: Pick<BackupSpace, 'records'> | undefined,
  account: KindRows<AccountKind>,
  opts: { asClient?: boolean; preferPlan?: (here: BaseRecord, incoming: BaseRecord) => boolean } = {},
): RestorePlan {
  const plan: RestorePlan = { put: [], space: zero(), account: zero(), programs: new Set() };
  const merge = <K extends Kind>(rows: KindRows<K>, counts: RestoreCounts, allowed: (k: K, r: BaseRecord) => boolean, space: boolean) => {
    for (const k of Object.keys(rows) as K[]) {
      for (const row of rows[k] ?? []) {
        if (!allowed(k, row)) {
          counts.trainers++;
          continue;
        }
        const here = local(k, row.id);
        const preferred = here && k === 'setPlans' && opts.preferPlan?.(here, row);
        const ours = here && !preferred && here.updatedAt >= row.updatedAt;
        const put = !here ? row : ours ? mergeVersions(k, here, row) : mergeVersions(k, row, here);
        if (put === here) counts[here.updatedAt > row.updatedAt ? 'keptNewer' : 'same']++;
        else {
          counts[here ? 'updated' : 'added']++;
          if (isDeleted(put) && !isDeleted(here)) counts.deleted++;
          plan.put.push({ kind: k, row: put });
          const p = space ? programOf(k as RecordKind, put) : undefined;
          if (p) plan.programs.add(p);
        }
      }
    }
  };
  if (section) merge<RecordKind>(section.records, plan.space, (k, r) => !opts.asClient || clientMayPush(k, r), true);
  merge<AccountKind>(account, plan.account, () => true, false);
  return plan;
}

/** "adds 40 · updates 12 · 300 already newer here · deletes 2", or "nothing to restore: it's all here". */
export function describeCounts(c: RestoreCounts): string {
  const parts = [
    c.added && `adds ${c.added.toLocaleString('en-US')}`,
    c.updated && `updates ${c.updated.toLocaleString('en-US')}`,
    c.keptNewer && `${c.keptNewer.toLocaleString('en-US')} already newer here`,
    c.deleted && `deletes ${c.deleted.toLocaleString('en-US')}`,
    c.same && `${c.same.toLocaleString('en-US')} the same`,
    c.trainers && `${c.trainers.toLocaleString('en-US')} your trainer’s to change`,
  ].filter(Boolean);
  return parts.length ? parts.join(' · ') : 'nothing in it';
}

/** "5 this version can't read yet: update the app and restore again · 2 too large", or nothing. */
export function describeSkipped(s: SkipCounts): string | undefined {
  const parts = [
    s.unknownKind && `${s.unknownKind.toLocaleString('en-US')} this version can’t read yet: update the app and restore again`,
    s.invalid && `${s.invalid.toLocaleString('en-US')} damaged`,
    s.tooLarge && `${s.tooLarge.toLocaleString('en-US')} too large to sync`,
    s.future && `${s.future.toLocaleString('en-US')} dated in the future`,
  ].filter(Boolean);
  return parts.length ? `left out: ${parts.join(' · ')}` : undefined;
}
