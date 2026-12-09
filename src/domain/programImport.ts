import { exerciseNoteIdFor, noteReplyIdFor, planIdFor } from './ids';
import type { RecordKind } from './kinds';
import type { Day, Exercise, ExerciseNote, ID, NoteReply, Program, SetLog, SetPlan, Workout } from './types';

/*
 * A Program import (see GLOSSARY.md): every record of an exported program, history included,
 * under new ids, so importing a file twice gives two programs and never clobbers one. Unlike a
 * Program copy, nothing is reset to week 1 or left behind. Built in memory; io.ts stores it.
 */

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
  /** Finished workouts (the calendar). Missing from files exported before them. */
  workouts?: Workout[];
}

/**
 * The space kinds a Program export holds, each in a field of its own name (`program` for the
 * one program). The format is versioned and saved by people, so its fields are written out here
 * and a new kind never joins it unnoticed: it goes here or in NOT_EXPORTED (a test checks every
 * space kind is in one of them).
 */
export const EXPORTED_KINDS: readonly RecordKind[] = ['programs', 'days', 'exercises', 'setPlans', 'setLogs', 'exerciseNotes', 'noteReplies', 'workouts'];

/** The space kinds a Program export leaves out, and why. */
export const NOT_EXPORTED: Partial<Record<RecordKind, string>> = {
  programStates: 'an imported program starts inactive',
};

export interface ImportRecords {
  program: Program;
  days: Day[];
  exercises: Exercise[];
  setPlans: SetPlan[];
  setLogs: SetLog[];
  exerciseNotes: ExerciseNote[];
  noteReplies: NoteReply[];
  workouts: Workout[];
}

/** The file's records under new ids, every reference between them following. Never a draft. */
export function remapForImport(data: ProgramExport, opts: { newId: () => ID; now: number }): ImportRecords {
  const t = opts.now;
  const ids = new Map<ID, ID>();
  const map = (old: ID): ID => {
    let n = ids.get(old);
    if (!n) ids.set(old, (n = opts.newId()));
    return n;
  };
  const programId = map(data.program.id);
  const { draft: _draft, ...program } = data.program;
  const days = data.days.map((d): Day => ({ ...d, id: map(d.id), programId, updatedAt: t }));
  const exercises = data.exercises.map(
    (e): Exercise => ({
      ...e,
      id: map(e.id),
      programId,
      dayId: map(e.dayId),
      replacedById: e.replacedById ? map(e.replacedById) : undefined,
      swapOf: e.swapOf ? map(e.swapOf) : undefined,
      updatedAt: t,
    }),
  );
  // Slot-derived plan ids, live plans first; where older data has two plans for one slot (a
  // removed one), the later gets a fresh id.
  const taken = new Set<ID>();
  for (const s of [...data.setPlans].sort((x, y) => Number(x.deletedAt !== undefined) - Number(y.deletedAt !== undefined))) {
    const slot = planIdFor(map(s.exerciseId), s.week, s.setNumber);
    ids.set(s.id, taken.has(slot) ? opts.newId() : slot);
    taken.add(slot);
  }
  const setPlans = data.setPlans.map((s): SetPlan => ({ ...s, id: map(s.id), programId, exerciseId: map(s.exerciseId), updatedAt: t }));
  const setLogs = data.setLogs.map((l): SetLog => ({ ...l, id: map(l.id), programId, exerciseId: map(l.exerciseId), setPlanId: map(l.setPlanId), updatedAt: t }));
  const exerciseNotes = (data.exerciseNotes ?? []).map(
    (n): ExerciseNote => ({ ...n, id: exerciseNoteIdFor(map(n.exerciseId), n.week), programId, exerciseId: map(n.exerciseId), updatedAt: t }),
  );
  const noteReplies = (data.noteReplies ?? []).map(
    (n): NoteReply => ({ ...n, id: noteReplyIdFor(map(n.exerciseId), n.week), programId, exerciseId: map(n.exerciseId), updatedAt: t }),
  );
  const workouts = (data.workouts ?? []).map((w): Workout => ({ ...w, id: map(w.id), programId, dayId: map(w.dayId), updatedAt: t }));
  return { program: { ...program, id: programId, createdAt: t, updatedAt: t }, days, exercises, setPlans, setLogs, exerciseNotes, noteReplies, workouts };
}
