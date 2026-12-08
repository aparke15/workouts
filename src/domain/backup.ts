import { ACCOUNT_KINDS, RECORD_KINDS, type AccountKind, type Kind, type RecordKind } from './kinds';
import { ONE_OFFS_ID } from './oneOff';
import type { BaseRecord, ID } from './types';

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
 * at least as new; otherwise the server's stands (the same rule as a pull, replicator.ts).
 */
export function overlay<K extends Kind>(server: KindRows<K>, phone: KindRows<K>, pending: ReadonlySet<string>): KindRows<K> {
  const out: KindRows<K> = {};
  const kinds = new Set([...Object.keys(server), ...Object.keys(phone)] as K[]);
  for (const k of kinds) {
    const rows = new Map((server[k] ?? []).map((r) => [r.id, r]));
    for (const r of phone[k] ?? []) {
      if (!pending.has(`${k}:${r.id}`)) continue;
      const theirs = rows.get(r.id);
      if (!theirs || r.updatedAt >= theirs.updatedAt) rows.set(r.id, r);
    }
    out[k] = [...rows.values()];
  }
  return out;
}

/** Program structure: the trainer's in a client space. Every other kind is training. */
const STRUCTURE: readonly string[] = ['programs', 'days', 'exercises', 'setPlans'];
/** The kinds whose rows say a program was trained in. */
const TRAINED: readonly string[] = ['setLogs', 'workouts', 'exerciseNotes'];

const programOf = (kind: string, r: BaseRecord): ID | undefined => (kind === 'programs' ? r.id : (r as { programId?: ID }).programId);

/**
 * A client's own training in their trainer's space (see the spec's "a client's section"): every
 * row that isn't program structure (logs, workouts, notes, program states, and any kind added
 * later), the one-off workouts, and the structure of each program they trained in (one with a
 * set log, workout or note), so a log's exercise and goal are in the file. The trainer's other
 * programs stay out: they're the trainer's.
 */
export function clientTraining(rows: KindRows<RecordKind>): KindRows<RecordKind> {
  const trained = new Set<ID>([ONE_OFFS_ID]);
  for (const k of TRAINED) for (const r of rows[k as RecordKind] ?? []) {
    const p = programOf(k, r);
    if (p) trained.add(p);
  }
  const out: KindRows<RecordKind> = {};
  for (const k of Object.keys(rows) as RecordKind[]) {
    const list = rows[k] ?? [];
    out[k] = STRUCTURE.includes(k) ? list.filter((r) => trained.has(programOf(k, r) ?? '')) : list;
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
 * couldn't sync · backed up 12 days ago`. Parts that don't apply drop out; with no sync it's
 * `kept on this phone only · backed up never`.
 */
export function storageLine(f: StorageFacts): StoragePart[] {
  const backup: StoragePart = { text: f.lastExportAt ? `backed up ${daysAgo(f.lastExportAt, f.now)}` : 'backed up never' };
  if (!f.syncOn) return [{ text: 'kept on this phone only' }, backup];
  const out: StoragePart[] = [];
  if (f.lastSyncedAt) out.push({ text: `last synced ${whenSynced(f.lastSyncedAt, f.now)}` });
  out.push({ text: f.waiting > 0 ? `${f.waiting} waiting` : 'nothing waiting' });
  if (f.refused > 0) out.push({ text: `${f.refused} couldn't sync`, bad: true, refused: true });
  out.push(backup);
  return out;
}
