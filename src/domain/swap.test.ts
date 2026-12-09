import { describe, expect, it } from 'vitest';
import { asDifferentExercise, giverOf, swapsOf, todaySwap } from './swap';
import type { Exercise } from './types';

const ex = (over: Partial<Exercise> = {}): Exercise => ({
  id: 'press',
  programId: 'p',
  dayId: 'd',
  name: 'leg press',
  order: 2,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  startWeight: 200,
  progression: { type: 'double_progression', increment: 10, unit: 'kg' },
  restSeconds: 120,
  weekSetCounts: {},
  activeFromWeek: 1,
  supersetId: 's',
  perSide: { weight: true },
  bar: 'none',
  notes: 'feet high',
  createdAt: 1,
  updatedAt: 1,
  ...over,
});

describe('todaySwap', () => {
  it('copies the slot, not the exercise', () => {
    const r = todaySwap(ex(), 3, 2, ' hack squat ', 100);
    expect(r).toEqual({
      programId: 'p',
      dayId: 'd',
      name: 'hack squat',
      order: 2.5,
      metric: 'weight_reps',
      repRange: '8-12',
      defaultSets: 2,
      startWeight: 100,
      progression: { type: 'none', increment: 10, unit: 'kg' },
      restSeconds: 120,
      weekSetCounts: {},
      activeFromWeek: 3,
      activeUntilWeek: 3,
      supersetId: 's',
      swapOf: 'press',
    });
  });

  it('points a swap of a swap at the planned exercise, just after it', () => {
    const r = todaySwap(ex({ id: 'r1', order: 2.5, swapOf: 'press' }), 3, 1, 'squat');
    expect(r.swapOf).toBe('press');
    expect(r.order).toBeCloseTo(2.51);
  });

  it('refuses a timer, or nothing to swap', () => {
    expect(() => todaySwap(ex({ metric: 'interval' }), 1, 3, 'x')).toThrow();
    expect(() => todaySwap(ex(), 1, 0, 'x')).toThrow();
  });
});

describe('reading swaps', () => {
  const planned = ex({ weekSetCounts: { 2: 0, 3: 1, 5: 4 } });
  const r2 = ex({ id: 'r2', name: 'hack squat', order: 2.5, swapOf: 'press', activeFromWeek: 2, activeUntilWeek: 2 });
  const r3 = ex({ id: 'r3', name: 'squat', order: 2.5, swapOf: 'press', activeFromWeek: 3, activeUntilWeek: 3 });
  const r3b = ex({ id: 'r3b', name: 'lunge', order: 2.51, swapOf: 'press', activeFromWeek: 3, activeUntilWeek: 3 });
  const gone = ex({ id: 'r4', order: 2.5, swapOf: 'press', activeFromWeek: 4, activeUntilWeek: 4, deletedAt: 5 });
  const all = [planned, r2, r3, r3b, gone];

  it('lists the latest live replacement per week', () => {
    const m = swapsOf(all, 'press');
    expect([...m.keys()].sort()).toEqual([2, 3]);
    expect(m.get(3)?.name).toBe('lunge');
  });

  it('finds who gave a replacement its sets', () => {
    expect(giverOf(r2, all)?.id).toBe('press');
    expect(giverOf(r3b, all)?.id).toBe('r3');
    expect(giverOf(planned, all)).toBeUndefined();
  });
});

describe('asDifferentExercise', () => {
  it('takes the new name and start weight, and drops what belonged to the old exercise', () => {
    const before = ex();
    const after = { ...before, ...asDifferentExercise(before, ' hack squat ', 100) };
    expect(after).toMatchObject({ name: 'hack squat', startWeight: 100 });
    expect(after.perSide).toBeUndefined();
    expect(after.bar).toBeUndefined();
    expect(after.notes).toBeUndefined();
  });

  it('keeps what describes the slot', () => {
    const timer = { rounds: 4 } as unknown as Exercise['timer'];
    const before = ex({ timer });
    const after = { ...before, ...asDifferentExercise(before, 'hack squat', 100) };
    expect(after).toMatchObject({
      id: 'press',
      metric: 'weight_reps',
      repRange: '8-12',
      defaultSets: 3,
      progression: { type: 'double_progression', increment: 10, unit: 'kg' },
      restSeconds: 120,
      supersetId: 's',
      timer,
    });
  });

  it('sets a start weight only for weight and reps', () => {
    for (const metric of ['reps_only', 'time', 'interval'] as const) {
      const patch = asDifferentExercise(ex({ metric, startWeight: undefined }), 'plank', 50);
      expect('startWeight' in patch && patch.startWeight).toBeFalsy();
    }
  });
});
