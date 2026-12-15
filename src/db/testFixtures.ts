import type { Progression } from '../domain/types';
import type { ExerciseInput } from './repo';
import type { BuiltinTemplate } from './templates';

/*
 * A fixed program for tests, so they don't change whenever the built-in templates do.
 * Synthetic numbers only. (Imported by tests, never by the app.)
 */

const dp: Progression = { type: 'double_progression', increment: 5, unit: 'lb' };
const none: Progression = { type: 'none', increment: 0, unit: 'lb' };
const lift = (name: string, repRange: string, startWeight?: number): ExerciseInput => ({ name, metric: 'weight_reps', repRange, defaultSets: 3, startWeight, progression: dp, restSeconds: 90 });
const cardio: ExerciseInput = { name: 'cardio', metric: 'time', repRange: '20m-30m', defaultSets: 1, progression: none, restSeconds: 0 };

export const TEST_TEMPLATE: BuiltinTemplate = {
  id: 'test',
  name: 'test program',
  summary: '',
  level: 'beginner',
  equipment: ['barbell', 'dumbbell', 'cable', 'bench'],
  weeks: 6,
  days: [
    {
      name: 'strength a',
      type: 'strength',
      exercises: [
        lift('dumbbell back squat', '8-12', 65),
        lift('overhead press', '8-12', 45),
        lift('romanian deadlift', '8-12'),
        lift('lat pulldown', '10-15'),
        { name: 'plank', metric: 'time', repRange: '30s-45s', defaultSets: 4, progression: none, restSeconds: 60 },
        { name: 'glute hyperextension', metric: 'reps_only', repRange: '12-20', defaultSets: 3, progression: none, restSeconds: 60 },
      ],
    },
    { name: 'cardio a', type: 'cardio', exercises: [cardio] },
    { name: 'strength b', type: 'strength', notes: 'no exercises yet' },
    { name: 'cardio b', type: 'cardio', exercises: [cardio] },
    { name: 'strength c', type: 'strength', notes: 'no exercises yet' },
  ],
};
