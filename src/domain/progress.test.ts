import { describe, expect, it } from 'vitest';
import { sortedExercisesFor, type ProgramSnapshot } from './progress';
import type { Exercise, SetPlan } from './types';

const T = 1;

const exercise = (id: string, dayId: string, order: number): Exercise => ({
  id,
  programId: 'p',
  dayId,
  createdAt: T,
  updatedAt: T,
  name: id,
  order,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  progression: { type: 'none', increment: 0, unit: 'lb' },
  restSeconds: 90,
  weekSetCounts: {},
  activeFromWeek: 1,
});

const plan = (exerciseId: string, week: number): SetPlan => ({ id: `${exerciseId}-${week}`, programId: 'p', exerciseId, week, setNumber: 1, createdAt: T, updatedAt: T });

describe('sortedExercisesFor', () => {
  it("returns a day's exercises with sets planned that week, in order", () => {
    const s: ProgramSnapshot = {
      weeks: 2,
      days: [],
      exercises: [exercise('press', 'a', 2), exercise('squat', 'a', 0), exercise('row', 'a', 1), exercise('curl', 'a', 3), exercise('deadlift', 'b', 0)],
      plans: [plan('press', 1), plan('squat', 1), plan('row', 1), plan('curl', 2), plan('deadlift', 1)],
      logs: [],
    };
    // curl has no sets planned in week 1; deadlift is on another day.
    expect(sortedExercisesFor(s, 'a', 1).map((e) => e.id)).toEqual(['squat', 'row', 'press']);
    expect(sortedExercisesFor(s, 'a', 2).map((e) => e.id)).toEqual(['curl']);
  });
});
