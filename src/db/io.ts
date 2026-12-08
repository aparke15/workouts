import { isBackupFile } from '../domain/backup';
import { KINDS, type RecordKind } from '../domain/kinds';
import { isValidRecord } from '../domain/validate';
import { db, newId, now, withoutSyncMark } from './db';
import { tx } from './repo';
import { exerciseNoteIdFor, noteReplyIdFor, planIdFor } from '../domain/ids';
import type { Day, Exercise, ExerciseNote, ID, NoteReply, Program, SetLog, SetPlan } from '../domain/types';

export const EXPORT_FORMAT = 'liftlog';
export const EXPORT_VERSION = 1;

export interface ProgramExport {
  format: typeof EXPORT_FORMAT;
  version: typeof EXPORT_VERSION;
  exportedAt: string;
  program: Program;
  days: Day[];
  exercises: Exercise[];
  setPlans: SetPlan[];
  setLogs: SetLog[];
  /** Missing from files exported before workout notes. */
  exerciseNotes?: ExerciseNote[];
  /** The trainer's replies to them. Missing from files exported before replies. */
  noteReplies?: NoteReply[];
}

/** Everything about one program, including archived records and logs. */
export async function exportProgram(programId: ID): Promise<ProgramExport> {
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
  // The file's own fields (the export format), each holding records of one kind.
  const groups: [RecordKind, Obj[]][] = [
    ['programs', [p]],
    ['days', arr(raw, 'days')],
    ['exercises', arr(raw, 'exercises')],
    ['setPlans', arr(raw, 'setPlans')],
    ['setLogs', arr(raw, 'setLogs')],
    ['exerciseNotes', raw['exerciseNotes'] === undefined ? [] : arr(raw, 'exerciseNotes')],
    ['noteReplies', raw['noteReplies'] === undefined ? [] : arr(raw, 'noteReplies')],
  ];
  for (const [kind, rows] of groups) {
    for (const r of rows) check(isValidRecord(kind, r), `${KINDS[kind].noun} is malformed or has values out of range`);
    check(new Set(rows.map((r) => r['id'])).size === rows.length, `${KINDS[kind].noun} id appears twice`);
  }
  return raw as unknown as ProgramExport;
}

/** Imports as a brand-new program (fresh ids), so importing twice never clobbers anything. */
export async function importProgram(data: ProgramExport): Promise<ID> {
  return tx(async () => {
    const ids = new Map<ID, ID>();
    const map = (old: ID): ID => {
      let n = ids.get(old);
      if (!n) ids.set(old, (n = newId()));
      return n;
    };
    const t = now();
    const programId = map(data.program.id);
    // An imported program is a finished one, never a draft.
    const { draft: _draft, ...program } = data.program;
    await db.programs.add({ ...program, id: programId, createdAt: t, updatedAt: t });
    await db.days.bulkAdd(data.days.map((d) => ({ ...d, id: map(d.id), programId, updatedAt: t })));
    await db.exercises.bulkAdd(
      data.exercises.map((e) => ({ ...e, id: map(e.id), programId, dayId: map(e.dayId), replacedById: e.replacedById ? map(e.replacedById) : undefined, swapOf: e.swapOf ? map(e.swapOf) : undefined, updatedAt: t })),
    );
    // Slot-derived plan ids, except where older data has two plans for one slot (e.g. a removed one).
    const taken = new Set<ID>();
    for (const s of [...data.setPlans].sort((x, y) => Number(x.deletedAt !== undefined) - Number(y.deletedAt !== undefined))) {
      const slot = planIdFor(map(s.exerciseId), s.week, s.setNumber);
      ids.set(s.id, taken.has(slot) ? newId() : slot);
      taken.add(slot);
    }
    await db.setPlans.bulkAdd(data.setPlans.map((s) => ({ ...s, id: map(s.id), programId, exerciseId: map(s.exerciseId), updatedAt: t })));
    await db.setLogs.bulkAdd(
      data.setLogs.map((l) => ({ ...l, id: map(l.id), programId, exerciseId: map(l.exerciseId), setPlanId: map(l.setPlanId), updatedAt: t })),
    );
    await db.exerciseNotes.bulkAdd(
      (data.exerciseNotes ?? []).map((n) => ({ ...n, id: exerciseNoteIdFor(map(n.exerciseId), n.week), programId, exerciseId: map(n.exerciseId), updatedAt: t })),
    );
    await db.noteReplies.bulkAdd(
      (data.noteReplies ?? []).map((n) => ({ ...n, id: noteReplyIdFor(map(n.exerciseId), n.week), programId, exerciseId: map(n.exerciseId), updatedAt: t })),
    );
    return programId;
  });
}

export { ImportError };
