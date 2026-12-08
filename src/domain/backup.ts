/*
 * Backups: one file with everything a person owns, restored by merging record by record (see
 * docs/specs/phase-24-data-safety.md). Pure: no I/O.
 */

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
