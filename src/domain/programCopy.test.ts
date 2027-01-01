import { describe, expect, it } from 'vitest';
import { copyProgram, countsForCopy, type CopyRecords, type ProgramSource } from './programCopy';
import { planIdFor } from './ids';
import { LIMITS } from './checks';
import { isValidRecord } from './validate';
import type { Day, Exercise, Program, SetPlan } from './types';

/*
 * A program of 3 weeks, two days: squat (3 sets, start 60, a goal change in week 2), press
 * (2 sets) and a run on the second day.
 */
const T = 100;
const stamp = { createdAt: T, updatedAt: T };
const program: Program = { id: 'p', ...stamp, name: 'block', weeks: 3, notes: 'notes', isTemplate: false, type: 'strength', tags: ['beginner'] };
const days: Day[] = [
  { id: 'd1', ...stamp, programId: 'p', name: 'push', order: 0, type: 'strength' },
  { id: 'd2', ...stamp, programId: 'p', name: 'run', order: 1, type: 'cardio' },
];
const ex = (over: Partial<Exercise> & Pick<Exercise, 'id' | 'name'>): Exercise => ({
  ...stamp,
  programId: 'p',
  dayId: 'd1',
  order: 0,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  progression: { type: 'fixed_increment', increment: 5, unit: 'lb' },
  restSeconds: 90,
  weekSetCounts: {},
  activeFromWeek: 1,
  ...over,
});
const squat = ex({ id: 'squat', name: 'squat', startWeight: 60, supersetId: 'a' });
const press = ex({ id: 'press', name: 'press', order: 1, defaultSets: 2, startWeight: 30, supersetId: 'a' });
const run = ex({ id: 'run', name: 'run', dayId: 'd2', metric: 'time', repRange: '20m', defaultSets: 1, progression: { type: 'none', increment: 0, unit: 'lb' } });
const override: SetPlan = { id: planIdFor('squat', 2, 1), ...stamp, programId: 'p', exerciseId: 'squat', week: 2, setNumber: 1, goalWeight: 65, goalReps: 8, override: { weight: 70, reps: 8, propagate: false } };
const src: ProgramSource = { program, days, exercises: [squat, press, run], plans: [override] };

const ids = () => {
  let n = 0;
  return () => `n${++n}`;
};
const copy = (s: ProgramSource = src, opts: Partial<Parameters<typeof copyProgram>[1]> = {}): CopyRecords =>
  copyProgram(s, { name: 'copy', into: 'library', weights: 'keep', newId: ids(), now: 1_000, ...opts });
const named = (c: CopyRecords, name: string) => c.exercises.find((e) => e.name === name)!;
const plansOf = (c: CopyRecords, name: string) => c.setPlans.filter((p) => p.exerciseId === named(c, name).id);

describe('copyProgram', () => {
  it('is a new program as of week 1: new ids, the same days and exercises, every set planned', () => {
    const c = copy();
    const old = new Set(['p', 'd1', 'd2', 'squat', 'press', 'run', override.id]);
    for (const r of [c.program, ...c.days, ...c.exercises, ...c.setPlans]) {
      expect(old.has(r.id)).toBe(false);
      expect(r).toMatchObject({ createdAt: 1_000, updatedAt: 1_000 });
    }
    expect(c.program).toMatchObject({ name: 'copy', weeks: 3, notes: 'notes', type: 'strength', isTemplate: false });
    expect(c.days.map((d) => [d.name, d.programId])).toEqual([
      ['push', c.program.id],
      ['run', c.program.id],
    ]);
    expect(c.exercises.map((e) => e.name)).toEqual(['squat', 'press', 'run']);
    expect(named(c, 'run').dayId).toBe(c.days[1]!.id);
    expect(named(c, 'squat').dayId).toBe(c.days[0]!.id);
    expect(plansOf(c, 'squat')).toHaveLength(9);
    expect(plansOf(c, 'press')).toHaveLength(6);
    expect(plansOf(c, 'run')).toHaveLength(3);
    for (const p of c.setPlans) {
      expect(p.programId).toBe(c.program.id);
      expect(p.id).toBe(planIdFor(p.exerciseId, p.week, p.setNumber));
    }
  });

  it('leaves behind a swapped-out exercise (its replacement takes its place) and a just-this-time one', () => {
    const swappedOut = { ...press, replacedById: 'arnold', activeUntilWeek: 1 };
    const arnold = ex({ id: 'arnold', name: 'arnold press', order: 1, activeFromWeek: 2, startWeight: 25 });
    const once = ex({ id: 'fly', name: 'cable fly', order: 2, activeFromWeek: 2, activeUntilWeek: 2 });
    const later = ex({ id: 'pull', name: 'face pull', order: 3, activeFromWeek: 2 });
    const gone = ex({ id: 'gone', name: 'deleted', order: 4, deletedAt: 50 });
    const c = copy({ ...src, exercises: [squat, swappedOut, arnold, once, later, gone, run] });
    expect(c.exercises.map((e) => e.name)).toEqual(['squat', 'arnold press', 'face pull', 'run']);
    expect(c.exercises.every((e) => e.activeFromWeek === 1 && e.activeUntilWeek === undefined && e.replacedById === undefined)).toBe(true);
    expect(plansOf(c, 'face pull')).toHaveLength(9);
    expect(named(c, 'arnold press').startWeight).toBe(25);
  });

  it("leaves a quick swap behind, and the week it took out of the planned exercise's set counts", () => {
    const planned = { ...press, weekSetCounts: { 2: 1, 3: 4 } };
    const quick = ex({ id: 'hack', name: 'hack press', order: 1.5, activeFromWeek: 2, activeUntilWeek: 2, defaultSets: 1, swapOf: 'press' });
    const c = copy({ ...src, exercises: [squat, planned, quick, run] });
    expect(c.exercises.map((e) => e.name)).not.toContain('hack press');
    expect(named(c, 'press').weekSetCounts).toEqual({ 3: 4 });
    expect(plansOf(c, 'press').filter((p) => p.week === 2)).toHaveLength(2);
    expect(plansOf(c, 'press').filter((p) => p.week === 3)).toHaveLength(4);
  });

  it('copies a superset label as it is', () => {
    expect(copy().exercises.map((e) => e.supersetId)).toEqual(['a', 'a', undefined]);
  });

  it("keeps tags in the library and leaves them behind for a client", () => {
    expect(copy(src, { into: 'library' }).program.tags).toEqual(['beginner']);
    const client = copy(src, { into: 'client' }).program;
    expect('tags' in client).toBe(false);
  });

  describe('weights', () => {
    const squatPlan = (c: CopyRecords, week: number) => plansOf(c, 'squat').find((p) => p.week === week && p.setNumber === 1)!;

    it('keep: start weights and goal changes come along', () => {
      const c = copy(src, { weights: 'keep' });
      expect(named(c, 'squat').startWeight).toBe(60);
      expect(squatPlan(c, 2).override).toEqual({ weight: 70, reps: 8, propagate: false });
    });

    describe('two goals set by hand for one set', () => {
      const later: SetPlan = { ...override, id: 'extra', override: { weight: 80, reps: 6, propagate: true }, overrideAt: 900, updatedAt: 200 };
      const earlier: SetPlan = { ...override, overrideAt: 500, updatedAt: 5_000 };

      it('keeps the one chosen last, in one plan for the set', () => {
        for (const plans of [[earlier, later], [later, earlier]])
          for (const into of ['library', 'client'] as const) {
            const c = copy({ ...src, plans }, { into });
            expect(plansOf(c, 'squat').map((p) => `${p.week}/${p.setNumber}`)).toEqual(['1/1', '1/2', '1/3', '2/1', '2/2', '2/3', '3/1', '3/2', '3/3']);
            expect(squatPlan(c, 2)).toMatchObject({ goalWeight: 65, override: { weight: 80, reps: 6, propagate: true }, overrideAt: 900 });
            expect(squatPlan(c, 3).goalWeight).toBe(85); // It carries on into later weeks.
          }
      });

      it('has no goal by hand when the last choice was to clear it', () => {
        const { override: _o, ...cleared } = later;
        const p = squatPlan(copy({ ...src, plans: [earlier, cleared] }), 2);
        expect(p.goalWeight).toBe(65);
        expect(p.override).toBeUndefined();
      });

      it('brings neither along without weights', () => {
        for (const weights of ['clear', { startWeights: {} }] as const) {
          const c = copy({ ...src, plans: [earlier, later] }, { weights });
          expect(plansOf(c, 'squat')).toHaveLength(9);
          expect(c.setPlans.some((p) => p.override)).toBe(false);
        }
      });
    });

    it('clear: no start weights and no goal changes', () => {
      const c = copy(src, { weights: 'clear' });
      expect(c.exercises.map((e) => e.startWeight)).toEqual([undefined, undefined, undefined]);
      expect(c.setPlans.some((p) => p.override)).toBe(false);
    });

    it('startWeights: the map wins where it has the exercise, else the source; no goal changes', () => {
      const c = copy(src, { weights: { startWeights: { squat: 80, press: undefined } } });
      expect(named(c, 'squat').startWeight).toBe(80);
      expect(named(c, 'press').startWeight).toBeUndefined();
      expect(named(c, 'run').startWeight).toBe(run.startWeight);
      expect(c.setPlans.some((p) => p.override)).toBe(false);
      expect(squatPlan(c, 1).goalWeight).toBe(80);
    });
  });

  it('keeps the cycle length; resets draft, ended and deleted; clamps the name', () => {
    const c = copy({ ...src, program: { ...program, cycleWeeks: 3, weeks: 6, draft: true, endedAt: 5, deletedAt: 6 } }, { name: 'x'.repeat(LIMITS.name + 10) });
    expect(c.program).toMatchObject({ cycleWeeks: 3, weeks: 6 });
    for (const k of ['draft', 'endedAt', 'deletedAt'] as const) expect(k in c.program).toBe(false);
    expect(c.program.name).toHaveLength(LIMITS.name);
  });

  it('makes a template or a draft when asked', () => {
    expect(copy(src, { isTemplate: true }).program.isTemplate).toBe(true);
    expect(copy({ ...src, program: { ...program, isTemplate: true } }).program.isTemplate).toBe(false);
    expect(copy(src, { draft: true }).program.draft).toBe(true);
  });

  it('makes records any phone would accept', () => {
    const c = copy({ ...src, program: { ...program, draft: true, endedAt: 5 } }, { into: 'client' });
    expect(isValidRecord('programs', c.program)).toBe(true);
    for (const d of c.days) expect(isValidRecord('days', d)).toBe(true);
    for (const e of c.exercises) expect(isValidRecord('exercises', e)).toBe(true);
    for (const p of c.setPlans) expect(isValidRecord('setPlans', p)).toBe(true);
  });
});

describe('countsForCopy', () => {
  it("leaves out the weeks given to a live quick swap", () => {
    const planned = { ...press, weekSetCounts: { 1: 1, 2: 0, 5: 4 } };
    const all = [
      planned,
      ex({ id: 'r1', name: 'a', swapOf: 'press', activeFromWeek: 1, activeUntilWeek: 1 }),
      ex({ id: 'r2', name: 'b', swapOf: 'press', activeFromWeek: 2, activeUntilWeek: 2 }),
      ex({ id: 'r3', name: 'c', swapOf: 'press', activeFromWeek: 5, activeUntilWeek: 5, deletedAt: 9 }),
    ];
    expect(countsForCopy(planned, all)).toEqual({ 5: 4 });
  });
});
