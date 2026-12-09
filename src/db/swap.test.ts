import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { copyProgram as copyForClient } from '../domain/programCopy';
import { effectiveGoal } from '../domain/goals';
import { groupSupersets } from '../domain/superset';
import { swapsOf } from '../domain/swap';
import { isValidRecord } from '../domain/validate';
import { sortedExercisesFor } from '../ui/screens/Today';
import { db, newId } from './db';
import { exportProgram, importProgram, parseExport } from './io';
import { copyProgram, loadProgram, logSet, setSupersetWithNext, swapExercise, swapForToday, unswap, type FullProgram } from './repo';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';
import { undoable } from './undo';
import { discardWorkout, finishWorkout, startWorkout } from './workout';
import { pastOneOffs, startOneOff } from './oneOff';
import { addExercise } from './repo';
import { ONE_OFFS_ID } from '../domain/oneOff';

let pid = '';
let full: FullProgram;
const load = async () => (full = (await loadProgram(pid))!);
const named = (f: FullProgram, name: string) => f.exercises.find((e) => e.name === name)!;
const plansOf = (f: FullProgram, exerciseId: string, week = 1) => f.plans.filter((p) => p.exerciseId === exerciseId && p.week === week).sort((a, b) => a.setNumber - b.setNumber);
const logSets = async (exerciseId: string, n: number, week = 1) => {
  for (const p of plansOf(await load(), exerciseId, week).slice(0, n)) await logSet(p.id, { weight: 45, reps: 12 });
};

beforeEach(async () => {
  await db.delete();
  await db.open();
  pid = await createFromTemplate(TEST_TEMPLATE, 'p');
  await load();
});

describe('a quick swap', () => {
  it('moves every open set to the replacement when nothing is logged', async () => {
    const press = named(full, 'overhead press');
    const nid = await swapForToday(press.id, 1, 'landmine press', 50);
    await load();
    expect(plansOf(full, press.id)).toHaveLength(0);
    const r = full.exercises.find((e) => e.id === nid)!;
    expect(r).toMatchObject({ name: 'landmine press', swapOf: press.id, activeFromWeek: 1, activeUntilWeek: 1, defaultSets: 3, startWeight: 50, order: press.order + 0.5 });
    expect(r.progression).toEqual({ type: 'none', increment: 5, unit: 'lb' });
    expect(plansOf(full, nid).map((p) => effectiveGoal(p).weight)).toEqual([50, 50, 50]);
    // Next week is as planned.
    expect(plansOf(full, press.id, 2)).toHaveLength(3);
    expect(full.exercises.filter((e) => e.swapOf).every((e) => isValidRecord('exercises', e))).toBe(true);
    // In the planned slot of the day.
    const day = sortedExercisesFor(full, press.dayId, 1).map((e) => e.name);
    expect(day.slice(0, 3)).toEqual(['dumbbell back squat', 'landmine press', 'romanian deadlift']);
  });

  it('leaves logged sets where they are and moves the rest', async () => {
    const press = named(full, 'overhead press');
    await logSets(press.id, 2);
    const nid = await swapForToday(press.id, 1, 'landmine press');
    await load();
    expect(plansOf(full, press.id)).toHaveLength(2);
    expect(full.logs.filter((l) => l.exerciseId === press.id)).toHaveLength(2);
    expect(plansOf(full, nid)).toHaveLength(1);
    expect(sortedExercisesFor(full, press.dayId, 1).map((e) => e.name).slice(1, 3)).toEqual(['overhead press', 'landmine press']);
  });

  it('is refused for a timer, or with nothing left open', async () => {
    const press = named(full, 'overhead press');
    await logSets(press.id, 3);
    await expect(swapForToday(press.id, 1, 'landmine press')).rejects.toThrow();
    const squat = named(full, 'dumbbell back squat');
    await db.exercises.update(squat.id, { metric: 'interval' });
    await expect(swapForToday(squat.id, 1, 'x')).rejects.toThrow();
  });

  it('undoes in one go', async () => {
    const press = named(full, 'overhead press');
    const before = plansOf(full, press.id).map((p) => p.id);
    const { value: nid, undo } = await undoable(() => swapForToday(press.id, 1, 'landmine press'));
    await undo();
    await load();
    expect(full.exercises.some((e) => e.id === nid)).toBe(false);
    expect(plansOf(full, press.id).map((p) => p.id)).toEqual(before);
    expect((await db.exercises.get(press.id))!.weekSetCounts).toEqual({});
  });

  it('unswaps while nothing is logged on it, giving the sets back', async () => {
    const press = named(full, 'overhead press');
    await logSets(press.id, 1);
    const nid = await swapForToday(press.id, 1, 'landmine press');
    expect(await unswap(nid)).toBe(press.id);
    await load();
    expect(plansOf(full, press.id)).toHaveLength(3);
    expect((await db.exercises.get(press.id))!.weekSetCounts).toEqual({});
    expect(full.exercises.some((e) => e.id === nid)).toBe(false);

    const again = await swapForToday(press.id, 1, 'landmine press');
    await logSets(again, 1);
    await expect(unswap(again)).rejects.toThrow();
  });

  it('swapped again: renamed while nothing is logged, else moved on, still pointing at the plan', async () => {
    const press = named(full, 'overhead press');
    const r1 = await swapForToday(press.id, 1, 'landmine press');
    expect(await swapForToday(r1, 1, 'push press')).toBe(r1);
    expect((await db.exercises.get(r1))!.name).toBe('push press');

    await logSets(r1, 1);
    const r2 = await swapForToday(r1, 1, 'dumbbell press');
    await load();
    expect(full.exercises.find((e) => e.id === r2)).toMatchObject({ swapOf: press.id, defaultSets: 2 });
    expect(plansOf(full, r1)).toHaveLength(1);
    expect(plansOf(full, r2)).toHaveLength(2);
    expect(swapsOf(full.exercises, press.id).get(1)?.id).toBe(r2);

    // Undoing the second gives its sets back to the first.
    expect(await unswap(r2)).toBe(r1);
    await load();
    expect(plansOf(full, r1)).toHaveLength(3);
    expect(plansOf(full, press.id)).toHaveLength(0);
  });

  it('refuses a permanent swap of the replacement, writing nothing', async () => {
    const press = named(full, 'overhead press');
    const nid = await swapForToday(press.id, 1, 'landmine press');
    const before = await db.exercises.toArray();
    await expect(swapExercise(nid, 'push press')).rejects.toThrow(/overhead press/);
    await logSets(nid, 1);
    await expect(swapExercise(nid, 'push press')).rejects.toThrow(/overhead press/);
    const after = await db.exercises.toArray();
    expect(after.filter((e) => e.id === nid || e.id === press.id)).toEqual(before.filter((e) => e.id === nid || e.id === press.id));
    expect(after).toHaveLength(before.length);
  });

  it('is undone by discarding the workout, chain and all', async () => {
    const press = named(full, 'overhead press');
    await startWorkout(pid, press.dayId, 1, 1);
    await logSets(press.id, 1);
    const r1 = await swapForToday(press.id, 1, 'landmine press');
    await logSets(r1, 1);
    await swapForToday(r1, 1, 'push press');
    await discardWorkout();
    await load();
    expect(full.exercises.filter((e) => e.swapOf)).toHaveLength(0);
    expect(plansOf(full, press.id)).toHaveLength(3);
    expect((await db.exercises.get(press.id))!.weekSetCounts).toEqual({});
    expect(full.logs).toHaveLength(0);
  });

  it('is left out of copies, assigning and its week cut with it; export keeps the link', async () => {
    const press = named(full, 'overhead press');
    await swapForToday(press.id, 1, 'landmine press');
    await load();
    const copy = (await loadProgram(await copyProgram(pid, { name: 'copy', isTemplate: false })))!;
    expect(copy.exercises.map((e) => e.name)).not.toContain('landmine press');
    expect(plansOf(copy, named(copy, 'overhead press').id)).toHaveLength(3);

    const assigned = copyForClient(full, { name: 'for sam', into: 'client', weights: 'keep', now: 1, newId });
    expect(assigned.exercises.map((e) => e.name)).not.toContain('landmine press');
    const aPress = assigned.exercises.find((e) => e.name === 'overhead press')!;
    expect(assigned.setPlans.filter((p) => p.exerciseId === aPress.id && p.week === 1)).toHaveLength(3);

    const imported = (await loadProgram(await importProgram(parseExport(JSON.parse(JSON.stringify(await exportProgram(pid)))))))!;
    const iPress = named(imported, 'overhead press');
    expect(named(imported, 'landmine press').swapOf).toBe(iPress.id);
    expect(iPress.id).not.toBe(press.id);
  });

  it("doesn't bump the planned exercise's next week when nothing of it was done", async () => {
    const press = named(full, 'overhead press');
    await swapForToday(press.id, 1, 'landmine press');
    await load();
    expect(plansOf(full, press.id, 2).map((p) => effectiveGoal(p).weight)).toEqual([45, 45, 45]);
  });

  it('keeps the replacement in its superset', async () => {
    const press = named(full, 'overhead press');
    await setSupersetWithNext(press.id, true);
    await swapForToday(press.id, 1, 'landmine press');
    await load();
    const groups = groupSupersets(sortedExercisesFor(full, press.dayId, 1)).map((g) => g.map((e) => e.name));
    expect(groups[1]).toEqual(['landmine press', 'romanian deadlift']);
  });

  it('works in a one-off workout, and the next one like it starts with the replacement', async () => {
    const dayId = await startOneOff({ name: 'hotel gym' }, 1_000);
    const pressId = await addExercise(dayId, { name: 'bench press', metric: 'weight_reps', repRange: '8-12', defaultSets: 3, startWeight: 135, progression: { type: 'none', increment: 5, unit: 'lb' }, restSeconds: 90, bar: 'barbell' }, { from: 1 });
    const nid = await swapForToday(pressId, 1, 'dumbbell bench press', 50);
    const oneOffs = (await loadProgram(ONE_OFFS_ID))!;
    expect(plansOf(oneOffs, pressId)).toHaveLength(0);
    expect(plansOf(oneOffs, nid)).toHaveLength(3);
    for (const p of plansOf(oneOffs, nid)) await logSet(p.id, { weight: 50, reps: 10 });
    await finishWorkout(2_000);

    expect((await pastOneOffs())[0]!.exercises).toEqual(['dumbbell bench press']);
    const again = await startOneOff({ name: 'again', from: dayId }, 3_000);
    const copies = (await loadProgram(ONE_OFFS_ID))!.exercises.filter((e) => e.dayId === again);
    expect(copies.map((e) => [e.name, e.defaultSets, e.swapOf])).toEqual([['dumbbell bench press', 3, undefined]]);
  });
});
