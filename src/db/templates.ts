import { addDay, addExercise, createProgram, tx, updateDay, type ExerciseInput } from './repo';
import type { DayType, ID, ProgramType, Progression, Unit } from '../domain/types';

/*
 * Built-in templates live in code, not the database: nothing is created until someone picks
 * one, so a new account starts empty and two phones never seed duplicates into a shared space.
 * Templates people save themselves are programs with isTemplate set, kept in their space.
 */

const dp: Progression = { type: 'double_progression', increment: 5, unit: 'lb' };
const none: Progression = { type: 'none', increment: 0, unit: 'lb' };

// Start weights are left blank: they're personal. Double progression picks up from the first logged sets.
const lift = (name: string, repRange: string): ExerciseInput => ({
  name,
  metric: 'weight_reps',
  repRange,
  defaultSets: 3,
  progression: dp,
  restSeconds: 90,
});

const timed = (name: string, range: string, sets: number, restSeconds: number): ExerciseInput => ({ name, metric: 'time', repRange: range, defaultSets: sets, progression: none, restSeconds });

const reps = (name: string, range: string): ExerciseInput => ({ name, metric: 'reps_only', repRange: range, defaultSets: 3, progression: none, restSeconds: 60 });

/** 45 seconds on, 15 off, four rounds. */
const circuit = (name: string) => timed(name, '45s', 4, 15);

export interface BuiltinTemplate {
  id: string;
  name: string;
  description: string;
  weeks: number;
  /** Strength if missing. */
  programType?: ProgramType;
  days: { name: string; type: DayType; exercises?: ExerciseInput[]; notes?: string }[];
}

export const BUILTIN_TEMPLATES: BuiltinTemplate[] = [
  {
    id: 'strength-cardio-5',
    name: 'strength + cardio, 5 days',
    description: '3 full-body strength days, an open cardio day and a 4-round circuit, for 6 weeks. every day is filled in; add your own start weights.',
    weeks: 6,
    days: [
      {
        name: 'strength a',
        type: 'strength',
        exercises: [
          lift('dumbbell back squat', '8-12'),
          lift('overhead press', '8-12'),
          lift('romanian deadlift', '8-12'),
          lift('lat pulldown', '10-15'),
          timed('plank', '30s-45s', 4, 60),
          reps('glute hyperextension', '12-20'),
        ],
      },
      {
        name: 'cardio a',
        type: 'cardio',
        notes: 'any steady cardio: a walk, hike, run, ride or class.',
        exercises: [timed('cardio of your choice', '20m-45m', 1, 0)],
      },
      {
        name: 'strength b',
        type: 'strength',
        exercises: [
          lift('bench press', '8-12'),
          lift('hip thrust', '8-12'),
          lift('pull-up negatives', '8-12'),
          lift('abduction machine', '10-15'),
          lift('seated cable row', '8-12'),
          timed('hollow body hold', '20s-30s', 4, 60),
        ],
      },
      {
        name: 'cardio b',
        type: 'cardio',
        notes: 'circuit: 45 seconds on, 15 off, through all ten moves. 4 rounds.',
        exercises: [
          circuit('jumping jacks'),
          circuit('crunches'),
          circuit('bodyweight squats'),
          circuit('high-plank shoulder taps'),
          circuit('mountain climbers'),
          circuit('russian twists'),
          circuit('jump squats'),
          circuit('dumbbell thrusters'),
          circuit('jump rope'),
          circuit('high knees'),
        ],
      },
      {
        name: 'strength c',
        type: 'strength',
        exercises: [
          lift('deadlift', '8-12'),
          lift('dumbbell row', '10-15'),
          lift('goblet squat', '8-12'),
          lift('face pull', '10-15'),
          lift('hammer curl', '8-12'),
          lift('adduction machine', '8-12'),
        ],
      },
    ],
  },
];

/** A pound increment as a sensible kilogram one: the nearest 1.25 kg, at least 1.25 (5 lb → 2.5 kg, 10 lb → 5 kg). */
export const kgIncrement = (lb: number): number => (lb > 0 ? Math.max(1.25, Math.round((lb * 0.45359237) / 1.25) * 1.25) : 0);

/**
 * Builds a new (non-template) program from a built-in template; with `draft`, one to edit before
 * creating it. With `unit: 'kg'`, the template's pound increments become kilogram ones.
 */
export function createFromTemplate(tpl: BuiltinTemplate, name: string, opts: { draft?: boolean; unit?: Unit } = {}): Promise<ID> {
  return tx(async () => {
    const id = await createProgram({ name, weeks: tpl.weeks, isTemplate: false, draft: opts.draft, type: tpl.programType });
    for (const d of tpl.days) {
      const dayId = await addDay(id, d.name, d.type);
      for (const ex of d.exercises ?? []) {
        const p = ex.progression;
        await addExercise(dayId, opts.unit === 'kg' && p.unit === 'lb' ? { ...ex, progression: { ...p, unit: 'kg', increment: kgIncrement(p.increment) } } : ex);
      }
      if (d.notes) await updateDay(dayId, { notes: d.notes });
    }
    return id;
  });
}
