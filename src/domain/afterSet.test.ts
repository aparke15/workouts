import { describe, expect, it } from 'vitest';
import { afterSet, nextExercise, restFor, type AfterSet } from './afterSet';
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

describe('after a set', () => {
  const day = [ex('warmup', undefined, 30), ex('squat', 'x', 90), ex('press', 'x', 60), ex('row', undefined, 45)];
  const plans = plansFor(day);
  const all = plans.map((p) => p.id);
  /** Everything logged except these plans. */
  const allBut = (...open: string[]) => logged(...all.filter((id) => !open.includes(id)));
  const SUPERSET_REST = { seconds: 90, label: 'squat + press' };

  const cases: [string, { exerciseId: string; planId: string; logged: ReadonlySet<string>; edit?: boolean; done?: boolean; day?: typeof day }, AfterSet][] = [
    ['an edit of a set already logged keeps the rest', { exerciseId: 'squat', planId: 'squat1', logged: logged('squat1'), edit: true }, { rest: 'keep', cheer: false }],
    ['a superset mid-round goes on to the next in the round, no rest', { exerciseId: 'squat', planId: 'squat1', logged: logged() }, { rest: 'stop', next: 'press', cheer: true }],
    ['a superset round over rests, then starts the next round', { exerciseId: 'press', planId: 'press1', logged: logged('squat1') }, { rest: SUPERSET_REST, next: 'squat', cheer: true }],
    ['a superset round over with only this exercise left stays here', { exerciseId: 'press', planId: 'press1', logged: logged('squat1', 'squat2') }, { rest: SUPERSET_REST, cheer: true }],
    ['a superset done, with more in the day, rests as the superset', { exerciseId: 'press', planId: 'press2', logged: logged('squat1', 'squat2', 'press1') }, { rest: SUPERSET_REST, cheer: true }],
    ['a plain exercise with a set left rests its own rest', { exerciseId: 'row', planId: 'row1', logged: logged() }, { rest: { seconds: 45, label: 'row' }, cheer: true }],
    ['a plain exercise done, with another exercise left, rests its own rest', { exerciseId: 'row', planId: 'row2', logged: logged('row1') }, { rest: { seconds: 45, label: 'row' }, cheer: true }],
    ["the day's last set stops the rest", { exerciseId: 'row', planId: 'row2', logged: allBut('row2') }, { rest: 'stop', cheer: true }],
    ['an exercise with no rest stops the rest', { exerciseId: 'row', planId: 'row1', logged: logged(), day: [ex('row', undefined, 0), ex('curl')] }, { rest: 'stop', cheer: true }],
    ['a skipped set rests and moves on like a done one, without a cheer', { exerciseId: 'press', planId: 'press1', logged: logged('squat1'), done: false }, { rest: SUPERSET_REST, next: 'squat', cheer: false }],
  ];

  it.each(cases)('%s', (_, { day: d = day, edit = false, done = true, ...rest }, expected) => {
    expect(afterSet({ day: d, plans: plansFor(d), edit, done, ...rest })).toEqual(expected);
  });

  describe('in a superset of three, rounds', () => {
    const ss = [ex('a', 'x'), ex('b', 'x'), ex('c', 'x')];
    const after = (exerciseId: string, planId: string, ...done: string[]) => afterSet({ day: ss, plans: plansFor(ss), logged: logged(...done), exerciseId, planId, edit: false, done: true });
    const rest = { seconds: 60, label: 'a + b + c' };

    it('go on to the next exercise without resting', () => expect(after('a', 'a1')).toEqual({ rest: 'stop', next: 'b', cheer: true }));
    it('rest after the last exercise, then start over', () => expect(after('c', 'c1', 'a1', 'b1')).toEqual({ rest, next: 'a', cheer: true }));
    it('skip an exercise with no set left', () => expect(after('a', 'a2', 'a1', 'b1', 'b2', 'c1')).toEqual({ rest: 'stop', next: 'c', cheer: true }));
    it('rest when the next round starts back at the top', () => expect(after('b', 'b2', 'a1', 'b1', 'c1', 'c2')).toEqual({ rest, next: 'a', cheer: true }));
    it('end when every set is done', () => expect(after('c', 'c2', 'a1', 'a2', 'b1', 'b2', 'c1')).toEqual({ rest: 'stop', cheer: true }));
  });

  describe('before a planned drop set', () => {
    const dropRow = { ...ex('row', undefined, 45), lastSet: 'drop' as const };
    const after = (d: Exercise[], exerciseId: string, planId: string, ...done: string[]) => afterSet({ day: d, plans: plansFor(d), logged: logged(...done), exerciseId, planId, edit: false, done: true });

    it("doesn't rest", () => expect(after([dropRow, ex('curl')], 'row', 'row1')).toEqual({ rest: 'stop', cheer: true }));
    it('rests as usual when the set after is normal', () => expect(after([{ ...dropRow, lastSet: undefined }, ex('curl')], 'row', 'row1')).toEqual({ rest: { seconds: 45, label: 'row' }, cheer: true }));
    it('rests as usual once the drop set is done', () => expect(after([dropRow, ex('curl')], 'row', 'row2', 'row1')).toEqual({ rest: { seconds: 45, label: 'row' }, cheer: true }));
    it('leaves a superset to its round rule', () => {
      const ss = [{ ...ex('a', 'x'), lastSet: 'drop' as const }, ex('b', 'x')];
      expect(after(ss, 'b', 'b1', 'a1')).toEqual({ rest: { seconds: 60, label: 'a + b' }, next: 'a', cheer: true });
    });
  });
});
