import { refsOf, slotIdOf, type RecordKind } from './kinds';
import type { BaseRecord, Day, Exercise, ExerciseNote, ID, NoteReply, Program, SetLog, SetPlan, Workout } from './types';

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

type Row = BaseRecord & Record<string, unknown>;

const isLive = (r: BaseRecord) => r.deletedAt === undefined || r.deletedAt === null;

/**
 * The file's records under new ids, every reference between them following (the kinds' refs,
 * kinds.ts). Ids built from a slot (slotId) are built again from the new references; where older
 * data has two rows in one slot (a removed one), the live one takes the slot and the other gets a
 * fresh id, its logs following it. Never a draft.
 */
export function remapForImport(data: ProgramExport, opts: { newId: (old: ID) => ID; now: number }): ImportRecords {
  const t = opts.now;
  const ids = new Map<ID, ID>();
  const map = (old: ID): ID => {
    let n = ids.get(old);
    if (!n) ids.set(old, (n = opts.newId(old)));
    return n;
  };
  const programId = map(data.program.id);
  const fileRows = (k: RecordKind): Row[] => (k === 'programs' ? [data.program] : ((data as unknown as Record<string, Row[] | undefined>)[k] ?? [])) as Row[];
  const withRefs = (k: RecordKind, r: Row): Row => {
    const out: Row = { ...r };
    for (const f of Object.keys(refsOf(k))) if (typeof r[f] === 'string') out[f] = map(r[f]);
    return out;
  };

  // Slot ids first, so the rows pointing at them (a log's set plan) follow.
  for (const k of EXPORTED_KINDS) {
    const slotId = slotIdOf(k);
    if (!slotId) continue;
    const taken = new Set<ID>();
    for (const r of [...fileRows(k)].sort((x, y) => Number(!isLive(x)) - Number(!isLive(y)))) {
      const slot = slotId(withRefs(k, r));
      ids.set(r.id, taken.has(slot) ? opts.newId(r.id) : slot);
      taken.add(slot);
    }
  }

  const rows = (k: RecordKind): Row[] => fileRows(k).map((r) => ({ ...withRefs(k, r), id: map(r.id), programId, updatedAt: t }));
  const { draft: _draft, ...program } = data.program;
  const as = <T>(k: RecordKind) => rows(k) as unknown as T[];
  return {
    program: { ...program, id: programId, createdAt: t, updatedAt: t },
    days: as<Day>('days'),
    exercises: as<Exercise>('exercises'),
    setPlans: as<SetPlan>('setPlans'),
    setLogs: as<SetLog>('setLogs'),
    exerciseNotes: as<ExerciseNote>('exerciseNotes'),
    noteReplies: as<NoteReply>('noteReplies'),
    workouts: as<Workout>('workouts'),
  };
}
