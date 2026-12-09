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
import { copyProgram, loadProgram, logSet, recommendationsFor, setSupersetWithNext, type FullProgram } from './repo';
import { quickSwap, swap, undoQuickSwapsSince, unswap } from './swap';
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
    const nid = await quickSwap(press.id, 1, 'landmine press', 50);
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
    const nid = await quickSwap(press.id, 1, 'landmine press');
    await load();
    expect(plansOf(full, press.id)).toHaveLength(2);
    expect(full.logs.filter((l) => l.exerciseId === press.id)).toHaveLength(2);
    expect(plansOf(full, nid)).toHaveLength(1);
    expect(sortedExercisesFor(full, press.dayId, 1).map((e) => e.name).slice(1, 3)).toEqual(['overhead press', 'landmine press']);
  });

  it('is refused for a timer, or with nothing left open', async () => {
    const press = named(full, 'overhead press');
    await logSets(press.id, 3);
    await expect(quickSwap(press.id, 1, 'landmine press')).rejects.toThrow();
    const squat = named(full, 'dumbbell back squat');
    await db.exercises.update(squat.id, { metric: 'interval' });
    await expect(quickSwap(squat.id, 1, 'x')).rejects.toThrow();
  });

  it('undoes in one go', async () => {
    const press = named(full, 'overhead press');
    const before = plansOf(full, press.id).map((p) => p.id);
    const { value: nid, undo } = await undoable(() => quickSwap(press.id, 1, 'landmine press'));
    await undo();
    await load();
    expect(full.exercises.some((e) => e.id === nid)).toBe(false);
    expect(plansOf(full, press.id).map((p) => p.id)).toEqual(before);
    expect((await db.exercises.get(press.id))!.weekSetCounts).toEqual({});
  });

  it('unswaps while nothing is logged on it, giving the sets back', async () => {
    const press = named(full, 'overhead press');
    await logSets(press.id, 1);
    const nid = await quickSwap(press.id, 1, 'landmine press');
    expect(await unswap(nid)).toBe(press.id);
    await load();
    expect(plansOf(full, press.id)).toHaveLength(3);
    expect((await db.exercises.get(press.id))!.weekSetCounts).toEqual({});
    expect(full.exercises.some((e) => e.id === nid)).toBe(false);

    const again = await quickSwap(press.id, 1, 'landmine press');
    await logSets(again, 1);
    await expect(unswap(again)).rejects.toThrow();
  });

  it('swapped again: renamed while nothing is logged, else moved on, still pointing at the plan', async () => {
    const press = named(full, 'overhead press');
    const r1 = await quickSwap(press.id, 1, 'landmine press');
    expect(await quickSwap(r1, 1, 'push press')).toBe(r1);
    expect((await db.exercises.get(r1))!.name).toBe('push press');

    await logSets(r1, 1);
    const r2 = await quickSwap(r1, 1, 'dumbbell press');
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

  it('is undone by discarding the workout, chain and all', async () => {
    const press = named(full, 'overhead press');
    await startWorkout(pid, press.dayId, 1, 1);
    await logSets(press.id, 1);
    const r1 = await quickSwap(press.id, 1, 'landmine press');
    await logSets(r1, 1);
    await quickSwap(r1, 1, 'push press');
    await discardWorkout();
    await load();
    expect(full.exercises.filter((e) => e.swapOf)).toHaveLength(0);
    expect(plansOf(full, press.id)).toHaveLength(3);
    expect((await db.exercises.get(press.id))!.weekSetCounts).toEqual({});
    expect(full.logs).toHaveLength(0);
  });

  it('is left out of copies, assigning and its week cut with it; export keeps the link', async () => {
    const press = named(full, 'overhead press');
    await quickSwap(press.id, 1, 'landmine press');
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
    await quickSwap(press.id, 1, 'landmine press');
    await load();
    expect(plansOf(full, press.id, 2).map((p) => effectiveGoal(p).weight)).toEqual([45, 45, 45]);
  });

  it('keeps the replacement in its superset', async () => {
    const press = named(full, 'overhead press');
    await setSupersetWithNext(press.id, true);
    await quickSwap(press.id, 1, 'landmine press');
    await load();
    const groups = groupSupersets(sortedExercisesFor(full, press.dayId, 1)).map((g) => g.map((e) => e.name));
    expect(groups[1]).toEqual(['landmine press', 'romanian deadlift']);
  });

  it('works in a one-off workout, and the next one like it starts with the replacement', async () => {
    const dayId = await startOneOff({ name: 'hotel gym' }, 1_000);
    const pressId = await addExercise(dayId, { name: 'bench press', metric: 'weight_reps', repRange: '8-12', defaultSets: 3, startWeight: 135, progression: { type: 'none', increment: 5, unit: 'lb' }, restSeconds: 90, bar: 'barbell' }, { from: 1 });
    const nid = await quickSwap(pressId, 1, 'dumbbell bench press', 50);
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

describe('a permanent swap', () => {
  it("is refused for a quick swap's replacement, writing nothing", async () => {
    const press = named(full, 'overhead press');
    const nid = await quickSwap(press.id, 1, 'landmine press');
    const before = await db.exercises.toArray();
    await expect(swap(nid, 'push press')).rejects.toThrow(/overhead press/);
    await logSets(nid, 1);
    await expect(swap(nid, 'push press')).rejects.toThrow(/overhead press/);
    const after = await db.exercises.toArray();
    expect(after.filter((e) => e.id === nid || e.id === press.id)).toEqual(before.filter((e) => e.id === nid || e.id === press.id));
    expect(after).toHaveLength(before.length);
  });

  it('keeps history under the old name, and the new exercise takes over', async () => {
    const press = named(full, 'overhead press');
    await logSets(press.id, 1);
    const nid = await swap(press.id, 'dumbbell shoulder press', 40);
    await load();
    const old = full.exercises.find((e) => e.id === press.id)!;
    expect(old.name).toBe('overhead press');
    expect(old.activeUntilWeek).toBe(1);
    expect(plansOf(full, press.id, 2)).toHaveLength(0);
    expect(plansOf(full, nid, 1)).toHaveLength(0);
    expect(plansOf(full, nid, 2).map((x) => x.goalWeight)).toEqual([40, 40, 40]);
  });

  it('just becomes the other exercise when nothing was ever logged on it', async () => {
    const press = named(full, 'overhead press');
    await db.exercises.update(press.id, { notes: 'elbows in', bar: 'barbell' });
    expect(await swap(press.id, ' push press ', 50)).toBe(press.id);
    await load();
    const after = full.exercises.find((e) => e.id === press.id)!;
    expect(after).toMatchObject({ name: 'push press', startWeight: 50 });
    expect([after.notes, after.bar]).toEqual([undefined, undefined]);
    expect(plansOf(full, press.id).map((x) => x.goalWeight)).toEqual([50, 50, 50]);
  });

  it("sets no start weight on an exercise that isn't weight and reps", async () => {
    const press = named(full, 'overhead press');
    await db.exercises.update(press.id, { metric: 'reps_only', startWeight: undefined });
    await swap(press.id, 'push-up', 30);
    expect((await db.exercises.get(press.id))!.startWeight).toBeUndefined();

    const squat = named(full, 'dumbbell back squat');
    await db.exercises.update(squat.id, { metric: 'time', startWeight: undefined });
    await logSets(squat.id, 1);
    const nid = await swap(squat.id, 'wall sit', 30);
    expect((await db.exercises.get(nid))!.startWeight).toBeUndefined();
  });

  it('copy applies chosen start weights and drops swapped-out exercises', async () => {
    const press = named(full, 'overhead press');
    await logSets(press.id, 1);
    await swap(press.id, 'arnold press', 30);
    const squat = named(full, 'dumbbell back squat');
    const next = (await loadProgram(await copyProgram(pid, { name: 'next', isTemplate: false, startWeights: { [squat.id]: 50 } })))!;
    const names = next.exercises.map((e) => e.name);
    expect(names).toContain('arnold press');
    expect(names).not.toContain('overhead press');
    const nsquat = named(next, 'dumbbell back squat');
    expect(nsquat.startWeight).toBe(50);
    expect(plansOf(next, nsquat.id).map((x) => x.goalWeight)).toEqual([50, 50, 50]);
    expect(next.logs).toHaveLength(0);
  });

  it("copy leaves a just-this-time exercise behind and runs a swap's replacement from week 1", async () => {
    const day = full.days[0]!.id;
    const input = (name: string) => ({ name, metric: 'weight_reps' as const, repRange: '10-12', defaultSets: 2, progression: { type: 'none' as const, increment: 0, unit: 'lb' as const }, restSeconds: 60 });
    await addExercise(day, input('cable fly'), { from: 1, until: 1 }); // "just this time", in week 1
    await addExercise(day, input('face pull'), { from: 2 }); // added for the rest of the program
    const press = named(full, 'overhead press');
    await logSets(press.id, 1);
    await swap(press.id, 'arnold press', 30); // from week 2 on

    for (const copy of [{ name: 'next', isTemplate: false }, { name: 'next', isTemplate: false, startWeights: {} }]) {
      const next = (await loadProgram(await copyProgram(pid, copy)))!;
      const names = next.exercises.map((e) => e.name);
      expect(names).not.toContain('cable fly');
      expect(names).not.toContain('overhead press');
      expect(named(next, 'arnold press')).toMatchObject({ activeFromWeek: 1, startWeight: 30 });
      expect(named(next, 'face pull').activeFromWeek).toBe(1);
      expect(next.exercises.every((e) => e.activeUntilWeek === undefined && e.replacedById === undefined)).toBe(true);
      expect(plansOf(next, named(next, 'arnold press').id)).toHaveLength(named(next, 'arnold press').defaultSets);
    }
    // Recommendations are for what the copy will have, so not the one-off.
    const recs = await recommendationsFor(pid, pid);
    expect(recs.map((r) => r.exercise.name)).not.toContain('cable fly');
  });
});

describe('undoing the quick swaps made since a workout started', () => {
  it('gives the sets back newest first, then deletes the replacements, leaving earlier ones alone', async () => {
    const squat = named(full, 'dumbbell back squat');
    const earlier = await quickSwap(squat.id, 1, 'leg press');
    await new Promise((r) => setTimeout(r, 5));
    const startedAt = Date.now();

    const press = named(full, 'overhead press');
    await logSets(press.id, 1);
    const r1 = await quickSwap(press.id, 1, 'landmine press'); // takes 2 sets
    await logSets(r1, 1);
    const r2 = await quickSwap(r1, 1, 'push press'); // takes r1's last one
    const t = Date.now() + 1;
    await undoQuickSwapsSince({ dayId: press.dayId, week: 1, startedAt }, t);

    // Oldest first would leave the press 2 sets: r1 would give back before r2 gave it its set.
    expect((await db.exercises.get(press.id))!.weekSetCounts).toEqual({});
    expect((await db.exercises.get(r1))!.deletedAt).toBe(t);
    expect((await db.exercises.get(r2))!.deletedAt).toBe(t);
    expect((await db.exercises.get(earlier))!.deletedAt).toBeUndefined();
    expect((await db.exercises.get(squat.id))!.weekSetCounts).toEqual({ 1: 0 });
  });
});
