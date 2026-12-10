import { describe, expect, it } from 'vitest';
import { allowedLastSet, allowedTypes, countsAsWork, dropWeight, judgedAgainstGoal, lastSetFor, plannedType, typeOf } from './setTypes';
import type { Exercise, SetLog, SetPlan } from './types';

const ex = (over: Partial<Exercise> = {}): Exercise => ({
  id: 'e',
  programId: 'p',
  dayId: 'd',
  name: 'bench press',
  order: 0,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  progression: { type: 'double_progression', increment: 5, unit: 'lb' },
  restSeconds: 90,
  weekSetCounts: {},
  activeFromWeek: 1,
  createdAt: 0,
  updatedAt: 0,
  ...over,
});
const plan = (setNumber: number, week = 1, exerciseId = 'e'): SetPlan => ({ id: `${exerciseId}:w${week}:s${setNumber}`, programId: 'p', exerciseId, week, setNumber, createdAt: 0, updatedAt: 0 });
const week = (n: number) => Array.from({ length: n }, (_, i) => plan(i + 1));
const log = (type?: SetLog['type']): SetLog => ({ id: 'l', programId: 'p', exerciseId: 'e', setPlanId: 'e:w1:s3', week: 1, date: 0, done: true, createdAt: 0, updatedAt: 0, type });

describe('the planned type', () => {
  it("is the exercise's last-set type on the week's last set only", () => {
    const amrap = ex({ lastSet: 'amrap' });
    expect(plannedType(amrap, plan(3), week(3))).toBe('amrap');
    expect(plannedType(amrap, plan(2), week(3))).toBeUndefined();
  });

  it('follows the last set when a set is added or removed', () => {
    const amrap = ex({ lastSet: 'amrap' });
    expect(plannedType(amrap, plan(3), week(4))).toBeUndefined();
    expect(plannedType(amrap, plan(4), week(4))).toBe('amrap');
    expect(plannedType(amrap, plan(2), week(2))).toBe('amrap');
  });

  it("ignores other exercises' and other weeks' plans", () => {
    const amrap = ex({ lastSet: 'amrap' });
    expect(plannedType(amrap, plan(3), [...week(3), plan(5, 1, 'other'), plan(4, 2)])).toBe('amrap');
  });

  it('is nothing with no last-set type, or one the metric does not allow', () => {
    expect(plannedType(ex(), plan(3), week(3))).toBeUndefined();
    expect(plannedType(ex({ metric: 'time', lastSet: 'amrap' }), plan(3), week(3))).toBeUndefined();
    expect(plannedType(ex({ metric: 'interval', lastSet: 'failure' }), plan(3), week(3))).toBeUndefined();
    expect(plannedType(ex({ metric: 'time', lastSet: 'failure' }), plan(3), week(3))).toBe('failure');
  });
});

describe('a set’s type', () => {
  it('is the logged type once logged, even a normal set on a planned AMRAP', () => {
    const amrap = ex({ lastSet: 'amrap' });
    expect(typeOf(amrap, plan(3), week(3), log())).toBeUndefined();
    expect(typeOf(amrap, plan(3), week(3), log('drop'))).toBe('drop');
    expect(typeOf(amrap, plan(3), week(3))).toBe('amrap');
  });

  it('is the planned type for a skipped set: a skip has none of its own', () => {
    expect(typeOf(ex({ lastSet: 'drop' }), plan(3), week(3), { ...log(), done: false })).toBe('drop');
    expect(typeOf(ex({ lastSet: 'drop' }), plan(2), week(3), { ...log(), done: false })).toBeUndefined();
  });
});

describe('what a type counts toward', () => {
  it('counts every set but warm-ups as work', () => {
    expect([undefined, 'warmup', 'drop', 'failure', 'amrap'].map((t) => countsAsWork(t as SetLog['type']))).toEqual([true, false, true, true, true]);
  });

  it('judges every set but warm-ups and drops against its goal', () => {
    expect([undefined, 'warmup', 'drop', 'failure', 'amrap'].map((t) => judgedAgainstGoal(t as SetLog['type']))).toEqual([true, false, false, true, true]);
  });
});

describe('the types each metric offers', () => {
  it('offers every type for weights, fewer for reps or time, none for timers', () => {
    expect(allowedTypes('weight_reps')).toEqual(['warmup', 'drop', 'failure', 'amrap']);
    expect(allowedTypes('reps_only')).toEqual(['warmup', 'failure', 'amrap']);
    expect(allowedTypes('time')).toEqual(['warmup', 'failure']);
    expect(allowedTypes('interval')).toEqual([]);
    expect(allowedLastSet('weight_reps')).toEqual(['amrap', 'drop', 'failure']);
    expect(allowedLastSet('time')).toEqual(['failure']);
    expect(lastSetFor('reps_only', 'amrap')).toBe('amrap');
    expect(lastSetFor('reps_only', 'drop')).toBeUndefined();
    expect(lastSetFor('weight_reps', undefined)).toBeUndefined();
  });
});

describe('the drop-set weight', () => {
  it("is 80% of the set before, rounded down to the exercise's step", () => {
    expect(dropWeight(185, ex())).toBe(145);
    expect(dropWeight(100, ex({ progression: { type: 'none', increment: 2.5, unit: 'kg' } }))).toBe(80);
  });

  it('steps by 5 lb or 2.5 kg with no increment', () => {
    expect(dropWeight(185, ex({ progression: { type: 'none', increment: 0, unit: 'lb' } }))).toBe(145);
    expect(dropWeight(57.5, ex({ progression: { type: 'none', increment: 0, unit: 'kg' } }))).toBe(45);
  });

  it('works on one side’s weight as given, and never goes below 0', () => {
    expect(dropWeight(25, ex({ perSide: { weight: true } }))).toBe(20);
    expect(dropWeight(5, ex())).toBe(0);
    expect(dropWeight(0, ex())).toBe(0);
  });
});
