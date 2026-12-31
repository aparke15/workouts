import { isBackupFile } from '../domain/backup';
import { KINDS, type RecordKind } from '../domain/kinds';
import { isValidRecord } from '../domain/validate';
import { SpaceLoadingError, TABLES, db, isUsable, newId, now, withoutSyncMark } from './db';
import { tx } from './repo';
import { EXPORT_FORMAT, EXPORTED_KINDS, EXPORT_VERSION, NOT_EXPORTED, remapForImport, type ProgramExport } from '../domain/programImport';
import type { ID } from '../domain/types';

export { EXPORT_FORMAT, EXPORTED_KINDS, EXPORT_VERSION, NOT_EXPORTED, type ProgramExport };

/**
 * Everything about one program, including archived records and logs. Not while the space is
 * still loading, unless the program was already whole here: part of it may not be here yet.
 */
export async function exportProgram(programId: ID): Promise<ProgramExport> {
  return db.transaction('r', [...TABLES], async () => {
    const loading = await db.loadingNow();
    if (loading && !isUsable(loading, programId)) throw new SpaceLoadingError("this space is still loading, so the file would miss some of the program. try again once it's all here.");
    return readProgram(programId);
  });
}

async function readProgram(programId: ID): Promise<ProgramExport> {
  const program = await db.programs.get(programId);
  if (!program) throw new Error('program not found');
  return {
    format: EXPORT_FORMAT,
    version: EXPORT_VERSION,
    exportedAt: new Date().toISOString(),
    program: withoutSyncMark(program),
    days: (await db.days.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    exercises: (await db.exercises.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    setPlans: (await db.setPlans.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    setLogs: (await db.setLogs.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    exerciseNotes: (await db.exerciseNotes.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    noteReplies: (await db.noteReplies.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    workouts: (await db.workouts.where('programId').equals(programId).toArray()).map(withoutSyncMark),
  };
}

export function downloadJson(filename: string, data: unknown): void {
  downloadText(filename, JSON.stringify(data, null, 2), 'application/json');
}

export function downloadText(filename: string, text: string, type: string): void {
  const blob = new Blob([text], { type });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

/**
 * Hands a file to the phone: the share sheet where it can take files (iOS: Save to Files,
 * AirDrop, Mail), else a download. Must run from a tap: Safari needs a fresh user activation.
 * 'cancelled' when the person closed the share sheet without saving.
 */
export async function shareOrDownload(filename: string, text: string, type = 'application/json'): Promise<'shared' | 'downloaded' | 'cancelled'> {
  const file = new File([text], filename, { type });
  if (navigator.canShare?.({ files: [file] })) {
    try {
      await navigator.share({ files: [file] });
      return 'shared';
    } catch (e) {
      if (e instanceof DOMException && e.name === 'AbortError') return 'cancelled';
      // Refused for another reason (e.g. no user activation left): download instead.
    }
  }
  downloadText(filename, text, type);
  return 'downloaded';
}

// ---------- validation (hand-rolled to keep deps minimal) ----------

/** The fields every v1 file has; the ones added since (notes, replies, workouts) are optional. */
const IN_EVERY_FILE: readonly RecordKind[] = ['days', 'exercises', 'setPlans', 'setLogs'];

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === 'object' && v !== null && !Array.isArray(v);

class ImportError extends Error {}

function check(cond: boolean, what: string): asserts cond {
  if (!cond) throw new ImportError(`invalid file: ${what}`);
}

function arr(o: Obj, key: string): Obj[] {
  const v = o[key];
  check(Array.isArray(v) && v.every(isObj), key);
  return v as Obj[];
}

/**
 * Checks the file's structure here (format, version, the arrays, no repeated ids). Each record's
 * own fields are left to isValidRecord, the same rules as a synced record, so the two can't drift:
 * every metric, and the deletion markers a deleted account leaves, pass both the same way.
 */
export function parseExport(raw: unknown): ProgramExport {
  check(isObj(raw), 'not an object');
  if (isBackupFile(raw)) throw new ImportError("that's a full backup: restore it from account → restore");
  check(raw['format'] === EXPORT_FORMAT, 'not a workout guy export');
  check(raw['version'] === EXPORT_VERSION, `unsupported version ${String(raw['version'])}`);
  const p = raw['program'];
  check(isObj(p), 'program');
  // The file's own fields (the export format), each holding records of one kind. Every v1 file
  // has the first ones; a field added since may be missing from older files.
  const rowsOf = (kind: RecordKind): Obj[] => {
    if (kind === 'programs') return [p];
    return raw[kind] === undefined && !IN_EVERY_FILE.includes(kind) ? [] : arr(raw, kind);
  };
  for (const kind of EXPORTED_KINDS) {
    const rows = rowsOf(kind);
    for (const r of rows) check(isValidRecord(kind, r), `${KINDS[kind].noun} is malformed or has values out of range`);
    check(new Set(rows.map((r) => r['id'])).size === rows.length, `${KINDS[kind].noun} id appears twice`);
  }
  return raw as unknown as ProgramExport;
}

/**
 * Imports as a brand-new program (a Program import: fresh ids), so importing twice never clobbers anything.
 *
 * `leaveNotes`: for a trainer in a client's space. The server refuses a workout note from them, so
 * the file's notes stay out, and the replies with them: a reply alone reads as one to a deleted note.
 */
export async function importProgram(data: ProgramExport, { leaveNotes = false } = {}): Promise<ID> {
  return tx(async () => {
    const r = remapForImport(data, { newId, now: now() });
    await db.programs.add(r.program);
    await db.days.bulkAdd(r.days);
    await db.exercises.bulkAdd(r.exercises);
    await db.setPlans.bulkAdd(r.setPlans);
    await db.setLogs.bulkAdd(r.setLogs);
    if (!leaveNotes) {
      await db.exerciseNotes.bulkAdd(r.exerciseNotes);
      await db.noteReplies.bulkAdd(r.noteReplies);
    }
    await db.workouts.bulkAdd(r.workouts);
    return r.program.id;
  });
}

export { ImportError };
