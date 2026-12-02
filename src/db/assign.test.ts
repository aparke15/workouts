import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { copyForAssigning } from '../domain/assign';
import { isValidRecord } from '../domain/validate';
import { db, newId } from './db';
import { loadProgram, logSet, setGoalOverride, swapExercise, updateExercise, type FullProgram } from './repo';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';

let src: FullProgram;
const byName = <E extends { name: string }>(p: { exercises: E[] }, name: string): E => p.exercises.find((e) => e.name === name)!;

beforeEach(async () => {
  await db.delete();
  await db.open();
  const id = await createFromTemplate(TEST_TEMPLATE, "trainer's block");
  let p = (await loadProgram(id))!;
  const squat = byName(p, 'dumbbell back squat');
  await updateExercise(squat.id, { ...squat, startWeight: 60 });
  p = (await loadProgram(id))!;
  const plan = p.plans.find((x) => x.exerciseId === squat.id && x.week === 2 && x.setNumber === 1)!;
  await setGoalOverride(plan.id, { weight: 70, reps: 8 }, 'week');
  await logSet(p.plans.find((x) => x.exerciseId === squat.id && x.week === 1)!.id, { weight: 60, reps: 12 });
  await swapExercise(byName(p, 'overhead press').id, 'arnold press', 25);
  src = (await loadProgram(id))!;
});

const copy = (keepWeights: boolean) => copyForAssigning(src, { name: 'for sam', keepWeights, now: 1_000, newId });

describe('copyForAssigning', () => {
  it('is a fresh week-1 program: new ids, same days and exercises, swaps settled, every set planned, no logs', () => {
    const c = copy(false);
    const before = new Set([src.program.id, ...src.days.map((d) => d.id), ...src.exercises.map((e) => e.id), ...src.plans.map((p) => p.id)]);
    for (const r of [c.program, ...c.days, ...c.exercises, ...c.setPlans]) expect(before.has(r.id)).toBe(false);
    expect(c.program).toMatchObject({ name: 'for sam', isTemplate: false, weeks: src.program.weeks, createdAt: 1_000, updatedAt: 1_000 });
    expect(c.program.endedAt).toBeUndefined();
    expect(c.days.map((d) => d.name)).toEqual(src.days.map((d) => d.name));
    const names = c.exercises.map((e) => e.name);
    expect(names).toContain('arnold press');
    expect(names).not.toContain('overhead press');
    expect(c.exercises.every((e) => e.activeFromWeek === 1 && e.replacedById === undefined && e.activeUntilWeek === undefined)).toBe(true);
    for (const e of c.exercises) {
      expect(c.days.some((d) => d.id === e.dayId)).toBe(true);
      expect(c.setPlans.filter((p) => p.exerciseId === e.id)).toHaveLength(e.defaultSets * c.program.weeks);
    }
    expect(c.setPlans.every((p) => p.programId === c.program.id)).toBe(true);
  });

  it('leaves weights out unless asked to keep them', () => {
    const squat = (c: ReturnType<typeof copy>) => byName(c, 'dumbbell back squat');
    const without = copy(false);
    expect(squat(without).startWeight).toBeUndefined();
    expect(without.setPlans.some((p) => p.override)).toBe(false);

    const kept = copy(true);
    expect(squat(kept).startWeight).toBe(60);
    const plan = kept.setPlans.find((p) => p.exerciseId === squat(kept).id && p.week === 2 && p.setNumber === 1)!;
    expect(plan.override).toMatchObject({ weight: 70, reps: 8 });
    expect(byName(kept, 'arnold press')).toMatchObject({ startWeight: 25 });
  });

  it('makes records any phone would accept, from a draft or ended program too', () => {
    const c = copyForAssigning({ ...src, program: { ...src.program, draft: true, endedAt: 5 } }, { name: 'x', keepWeights: true, now: 2_000, newId });
    expect(c.program.draft).toBeUndefined();
    expect(c.program.endedAt).toBeUndefined();
    expect(isValidRecord('programs', c.program)).toBe(true);
    for (const d of c.days) expect(isValidRecord('days', d)).toBe(true);
    for (const e of c.exercises) expect(isValidRecord('exercises', e)).toBe(true);
    for (const p of c.setPlans) expect(isValidRecord('setPlans', p)).toBe(true);
  });
});
