import { describe, expect, it } from 'vitest';
import { nextExercise, restFor } from './afterSet';
import type { Exercise, SetPlan } from './types';

const ex = (id: string, supersetId?: string, restSeconds = 60): Exercise => ({
  id,
  supersetId,
  restSeconds,
  programId: 'p',
  dayId: 'd',
  name: id,
  order: 0,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  progression: { type: 'none', increment: 0, unit: 'lb' },
  weekSetCounts: {},
  activeFromWeek: 1,
  createdAt: 0,
  updatedAt: 0,
});
/** Set plans `<exercise>1`, `<exercise>2`… for each exercise, `count` sets each. */
const plansFor = (day: Exercise[], count = 2): SetPlan[] =>
  day.flatMap((e) => Array.from({ length: count }, (_, i) => ({ id: `${e.id}${i + 1}`, programId: 'p', exerciseId: e.id, week: 1, setNumber: i + 1, createdAt: 0, updatedAt: 0 })));
const logged = (...ids: string[]) => new Set(ids);

describe('the next exercise', () => {
  it("is the superset's next exercise with a set left, before the rest of the day", () => {
    const day = [ex('warmup'), ex('squat', 'x'), ex('press', 'x'), ex('row')];
    expect(nextExercise({ day, plans: plansFor(day), logged: logged(), exerciseId: 'press' })?.id).toBe('squat');
  });

  it("is the day's first exercise with a set left once the superset is done", () => {
    const day = [ex('warmup'), ex('squat', 'x'), ex('press', 'x'), ex('row')];
    expect(nextExercise({ day, plans: plansFor(day), logged: logged('squat1', 'squat2'), exerciseId: 'press' })?.id).toBe('warmup');
  });

  it('skips exercises with no set left', () => {
    const day = [ex('warmup'), ex('squat', 'x'), ex('press', 'x'), ex('row')];
    expect(nextExercise({ day, plans: plansFor(day), logged: logged('warmup1', 'warmup2', 'squat1', 'squat2'), exerciseId: 'press' })?.id).toBe('row');
  });

  it('is nothing when every other exercise is done', () => {
    const day = [ex('squat'), ex('row')];
    expect(nextExercise({ day, plans: plansFor(day), logged: logged('row1', 'row2'), exerciseId: 'squat' })).toBeUndefined();
  });
});

describe('the rest', () => {
  it("is an exercise's own rest, labelled with its name", () => {
    expect(restFor([ex('squat', undefined, 120), ex('row')], 'squat')).toEqual({ seconds: 120, label: 'squat', perRound: false });
  });

  it("is a superset's longest rest, once per round, labelled with its exercises", () => {
    const day = [ex('warmup', undefined, 30), ex('squat', 'x', 90), ex('press', 'x', 60), ex('curl', 'x', 0)];
    expect(restFor(day, 'press')).toEqual({ seconds: 90, label: 'squat + press + curl', perRound: true });
  });
});
