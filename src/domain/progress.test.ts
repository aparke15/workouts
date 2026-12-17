import { describe, expect, it } from 'vitest';
import { canUnskip, isDaySkipped, sortedExercisesFor, type ProgramSnapshot } from './progress';
import type { Exercise, SetLog, SetPlan } from './types';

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

describe('isDaySkipped', () => {
  const log = (exerciseId: string, done: boolean): SetLog => ({ id: `log-${exerciseId}`, programId: 'p', exerciseId, setPlanId: `${exerciseId}-1`, week: 1, date: T, done, createdAt: T, updatedAt: T });
  const snap = (logs: SetLog[]): ProgramSnapshot => ({ weeks: 2, days: [], exercises: [exercise('squat', 'a', 0), exercise('row', 'a', 1)], plans: [plan('squat', 1), plan('row', 1), plan('squat', 2)], logs });

  it('is true only when every set is logged and none was done', () => {
    expect(isDaySkipped(snap([log('squat', false), log('row', false)]), 'a', 1)).toBe(true);
    expect(isDaySkipped(snap([log('squat', true), log('row', false)]), 'a', 1)).toBe(false);
    expect(isDaySkipped(snap([log('squat', false)]), 'a', 1)).toBe(false);
  });

  it('is false when a set was done and then removed', () => {
    const s = snap([log('squat', false), log('row', false), { ...log('squat', true), id: 'removed', setPlanId: 'gone' }]);
    expect(isDaySkipped(s, 'a', 1)).toBe(false);
  });

  it('can be taken back until a later week has logs', () => {
    expect(canUnskip(snap([log('squat', false)]), 1)).toBe(true);
    expect(canUnskip(snap([log('squat', false), { ...log('squat', true), id: 'later', setPlanId: 'squat-2', week: 2 }]), 1)).toBe(false);
  });

  it('looks at one week, and a day with nothing planned is never skipped', () => {
    const s = snap([log('squat', false), log('row', false)]);
    expect(isDaySkipped(s, 'a', 2)).toBe(false);
    expect(isDaySkipped(s, 'b', 1)).toBe(false);
  });
});
