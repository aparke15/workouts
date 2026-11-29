import { addDay, addExercise, createProgram, tx, updateDay, type ExerciseInput } from './repo';
import type { DayType, ID, Progression } from '../domain/types';

/*
 * Built-in templates live in code, not the database: nothing is created until someone picks
 * one, so a new account starts empty and two phones never seed duplicates into a shared space.
 * Templates people save themselves are programs with isTemplate set, kept in their space.
 */

const dp: Progression = { type: 'double_progression', increment: 5, unit: 'lb' };
const none: Progression = { type: 'none', increment: 0, unit: 'lb' };

const lift = (name: string, repRange: string, startWeight?: number): ExerciseInput => ({
  name,
  metric: 'weight_reps',
  repRange,
  defaultSets: 3,
  startWeight,
  progression: dp,
  restSeconds: 90,
});

const CARDIO: ExerciseInput = { name: 'cardio (edit me)', metric: 'time', repRange: '20m-30m', defaultSets: 1, progression: none, restSeconds: 0 };

export interface BuiltinTemplate {
  id: string;
  name: string;
  description: string;
  weeks: number;
  days: { name: string; type: DayType; exercises?: ExerciseInput[]; notes?: string }[];
}

export const BUILTIN_TEMPLATES: BuiltinTemplate[] = [
  {
    id: 'strength-cardio-5',
    name: 'strength + cardio, 5 days',
    description: '3 strength days and 2 cardio days for 6 weeks. strength a is filled in; b and c are yours to build.',
    weeks: 6,
    days: [
      {
        name: 'strength a',
        type: 'strength',
        exercises: [
          lift('dumbbell back squat', '8-12', 65),
          lift('overhead press', '8-12', 145),
          lift('romanian deadlift', '8-12'),
          lift('lat pulldown', '10-15'),
          { name: 'plank', metric: 'time', repRange: '30s-45s', defaultSets: 4, progression: none, restSeconds: 60 },
          { name: 'glute hyperextension', metric: 'reps_only', repRange: '12-20', defaultSets: 3, progression: none, restSeconds: 60 },
        ],
      },
      { name: 'cardio a', type: 'cardio', exercises: [CARDIO] },
      { name: 'strength b', type: 'strength', notes: 'placeholder: add exercises in the program editor' },
      { name: 'cardio b', type: 'cardio', exercises: [CARDIO] },
      { name: 'strength c', type: 'strength', notes: 'placeholder: add exercises in the program editor' },
    ],
  },
];

/** Builds a new (non-template) program from a built-in template. */
export function createFromTemplate(tpl: BuiltinTemplate, name: string): Promise<ID> {
  return tx(async () => {
    const id = await createProgram({ name, weeks: tpl.weeks, isTemplate: false });
    for (const d of tpl.days) {
      const dayId = await addDay(id, d.name, d.type);
      for (const ex of d.exercises ?? []) await addExercise(dayId, ex);
      if (d.notes) await updateDay(dayId, { notes: d.notes });
    }
    return id;
  });
}
