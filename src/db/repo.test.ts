import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { ACTIVE_PROGRAM, db } from './db';
import { isProgramComplete } from '../domain/programState';
import { TEST_TEMPLATE } from './testFixtures';
import { createFromTemplate } from './templates';
import {
  regenerate,
  addDay,
  addExercise,
  archiveExercise,
  copyProgram,
  createProgram,
  setProgramTags,
  toggleProgramTag,
  deleteProgram,
  endProgram,
  finishDraft,
  listDrafts,
  listSavedTemplates,
  listPrograms,
  queueNext,
  setInactive,
  addCycles,
  migrateActiveSetting,
  getActivePrograms,
  setProgramType,
  recommendationsFor,
  reopenProgram,
  updateExercise,
  changeSetCount,
  getActiveProgramId,
  loadProgram,
  logSet,
  removeLastWeek,
  removeSet,
  restoreExercise,
  setActiveProgram,
  setGoalOverride,
  type FullProgram,
} from './repo';
import { swap } from './swap';
import { startOneOff } from './oneOff';
import { ONE_OFFS_ID } from '../domain/oneOff';
import { exportProgram, importProgram, parseExport } from './io';
import { planIdFor } from '../domain/ids';
import { effectiveGoal } from '../domain/goals';
import { nextDay } from '../domain/progress';
import { undoable } from './undo';

async function active(): Promise<FullProgram> {
  const id = await getActiveProgramId();
  const p = id ? await loadProgram(id) : undefined;
  if (!p) throw new Error('no active program');
  return p;
}

const byName = (p: FullProgram, name: string) => {
  const e = p.exercises.find((x) => x.name === name);
  if (!e) throw new Error(`no ${name}`);
  return e;
};
const plansOf = (p: FullProgram, exId: string, week: number) =>
  p.plans.filter((x) => x.exerciseId === exId && x.week === week).sort((a, b) => a.setNumber - b.setNumber);

async function logWholeWeek(exId: string, week: number, reps: number) {
  for (const pl of plansOf(await active(), exId, week)) await logSet(pl.id, { weight: effectiveGoal(pl).weight, reps });
}

beforeEach(async () => {
  await db.delete();
  await db.open();
  await setActiveProgram(await createFromTemplate(TEST_TEMPLATE, 'current program'));
});

describe('built-in template', () => {
  it('builds a program from it, and nothing else exists until someone picks one', async () => {
    const programs = await db.programs.toArray();
    expect(programs.map((p) => [p.name, p.isTemplate])).toEqual([['current program', false]]);
    const p = await active();
    expect(p.program.weeks).toBe(6);
    expect([...p.days].sort((a, b) => a.order - b.order).map((d) => d.name)).toEqual(['strength a', 'cardio a', 'strength b', 'cardio b', 'strength c']);
    const squat = byName(p, 'dumbbell back squat');
    expect(plansOf(p, squat.id, 1).map((x) => [x.goalWeight, x.goalReps])).toEqual([[65, 12], [65, 12], [65, 12]]);
    expect(plansOf(p, byName(p, 'plank').id, 1).map((x) => x.goalTime)).toEqual([45, 45, 45, 45]);
    expect(nextDay(p, 1)?.name).toBe('strength a');
  });
});

describe('logging and progression', () => {
  it('hitting the top of the range bumps next week; logged weeks stay frozen', async () => {
    const squat = byName(await active(), 'dumbbell back squat');
    await logWholeWeek(squat.id, 1, 12);
    let p = await active();
    expect(plansOf(p, squat.id, 2).map((x) => x.goalWeight)).toEqual([70, 70, 70]);
    expect(plansOf(p, squat.id, 1).map((x) => x.goalWeight)).toEqual([65, 65, 65]);

    // changing defaults afterwards leaves week 1 alone
    await setGoalOverride(plansOf(p, squat.id, 2)[0]!.id, { weight: 80, reps: 10 }, 'future');
    p = await active();
    expect(plansOf(p, squat.id, 3).map((x) => effectiveGoal(x).weight)).toEqual([80, 70, 70]);
    expect(plansOf(p, squat.id, 3)[0]!.goalReps).toBe(10);
    expect(plansOf(p, squat.id, 1).map((x) => x.goalWeight)).toEqual([65, 65, 65]);
  });
});

describe('editing never deletes logged data', () => {
  it('archiving an exercise keeps its logs and restore brings it back', async () => {
    const squat = byName(await active(), 'dumbbell back squat');
    await logWholeWeek(squat.id, 1, 10);
    await archiveExercise(squat.id);
    expect((await active()).exercises.some((e) => e.id === squat.id)).toBe(false);
    expect(await db.setLogs.where('exerciseId').equals(squat.id).count()).toBe(3);
    await restoreExercise(squat.id);
    expect(plansOf(await active(), squat.id, 1)).toHaveLength(3);
  });

  it('removing a logged set archives it with its log', async () => {
    const squat = byName(await active(), 'dumbbell back squat');
    const [first] = plansOf(await active(), squat.id, 1);
    await logSet(first!.id, { weight: 65, reps: 12 });
    await removeSet(first!.id, 'week');
    const plan = await db.setPlans.get(first!.id);
    expect(plan?.deletedAt).toBeDefined();
    expect(await db.setLogs.where('setPlanId').equals(first!.id).count()).toBe(1);
    expect(plansOf(await active(), squat.id, 1)).toHaveLength(2);
    expect(plansOf(await active(), squat.id, 2)).toHaveLength(3);
  });

  it('removing a week with logs keeps the logs', async () => {
    const squat = byName(await active(), 'dumbbell back squat');
    const p = await active();
    const w6 = plansOf(p, squat.id, 6)[0]!;
    await logSet(w6.id, { weight: 65, reps: 12 });
    await removeLastWeek(p.program.id);
    expect((await active()).program.weeks).toBe(5);
    expect(await db.setLogs.where('setPlanId').equals(w6.id).count()).toBe(1);
  });

  it('adding a set this week only vs all future weeks', async () => {
    const squat = byName(await active(), 'dumbbell back squat');
    await changeSetCount(squat.id, 2, 1, 'week');
    let p = await active();
    expect([2, 3].map((w) => plansOf(p, squat.id, w).length)).toEqual([4, 3]);
    await changeSetCount(squat.id, 3, 1, 'future');
    p = await active();
    expect([2, 3, 4, 6].map((w) => plansOf(p, squat.id, w).length)).toEqual([4, 4, 4, 4]);
  });
});

describe('ending a program and starting the next', () => {
  it('an ended program stops regenerating until reopened', async () => {
    const p = await active();
    const id = p.program.id;
    const squat = byName(p, 'dumbbell back squat');
    await endProgram(id);
    expect(await getActiveProgramId()).toBeUndefined();
    await updateExercise(squat.id, { ...squat, startWeight: 100 });
    expect(plansOf((await loadProgram(id))!, squat.id, 2).map((x) => x.goalWeight)).toEqual([65, 65, 65]);
    await reopenProgram(id);
    expect(await getActiveProgramId()).toBe(id); // nothing else was active
    expect(plansOf(await active(), squat.id, 2).map((x) => x.goalWeight)).toEqual([100, 100, 100]);
  });

  it('recommends start weights from the finished program and applies them to the copy', async () => {
    const p = await active();
    const squat = byName(p, 'dumbbell back squat');
    const press = byName(p, 'overhead press');
    await logWholeWeek(squat.id, 1, 12); // 65 × 12 on every set → bump
    for (const pl of plansOf(await active(), press.id, 1)) await logSet(pl.id, { weight: 45, reps: 6 }); // under range → back off
    await endProgram(p.program.id);

    const recs = await recommendationsFor(p.program.id, p.program.id);
    const rec = (name: string) => recs.find((r) => r.exercise.name === name)?.rec;
    expect(rec('dumbbell back squat')).toMatchObject({ kind: 'bump', weight: 70 });
    expect(rec('overhead press')).toMatchObject({ kind: 'back_off', weight: 40 });
    expect(rec('romanian deadlift')).toMatchObject({ kind: 'none' });
  });

  describe('recommendations across units and ways of counting', () => {
    type Extra = Partial<Parameters<typeof addExercise>[1]>;
    const lift = (name: string, unit: 'kg' | 'lb', extra: Extra = {}) => ({
      name, metric: 'weight_reps' as const, repRange: '8-12', defaultSets: 1, restSeconds: 60,
      progression: { type: 'double_progression' as const, increment: 2.5, unit }, ...extra,
    });
    let days: Record<'old' | 'next', string>;
    let ids: Record<'old' | 'next', string>;
    beforeEach(async () => {
      ids = { old: await createProgram({ name: 'old', weeks: 2, isTemplate: false }), next: await createProgram({ name: 'next', weeks: 2, isTemplate: true }) };
      days = { old: await addDay(ids.old, 'gym', 'strength'), next: await addDay(ids.next, 'gym', 'strength') };
      // Never logged, so the old program stays on week 1 and each lift added below is planned from there.
      await addExercise(days.old, lift('untouched', 'kg'));
    });
    const logged = async (input: ReturnType<typeof lift>, week: number, weight: number, actual: { reps?: number; type?: 'warmup' } = { reps: 12 }) => {
      const id = await addExercise(days.old, input);
      await logSet(planIdFor(id, week, 1), { weight, ...actual });
      expect(await db.setLogs.where('exerciseId').equals(id).count()).toBe(1);
    };
    const suggested = async (input: ReturnType<typeof lift>) => {
      const id = await addExercise(days.next, input);
      const { exercise, rec, matched, ...notes } = (await recommendationsFor(ids.next, ids.old)).find((r) => r.exercise.id === id)!;
      return { weight: rec.weight, matched: matched !== undefined, ...notes };
    };

    it('converts to the next program\'s unit before adding its increment', async () => {
      await logged(lift('pull', 'lb'), 1, 100);
      await logged(lift('push', 'kg'), 1, 50);
      expect(await suggested(lift('pull', 'kg'))).toEqual({ weight: 48, matched: true, converted: true }); // 45.5 + 2.5
      expect(await suggested(lift('push', 'lb'))).toEqual({ weight: 112.5, matched: true, converted: true }); // 110 + 2.5
      expect(await suggested(lift('pull', 'lb'))).toEqual({ weight: 102.5, matched: true });
    });

    it('says so only when the week it used has a converted set', async () => {
      await logged(lift('raise', 'kg'), 1, 20);
      await logged(lift('raise', 'lb'), 2, 60);
      expect(await suggested(lift('raise', 'lb'))).toEqual({ weight: 62.5, matched: true });
    });

    it('leaves out sets whose weight or reps were counted differently, and says which', async () => {
      const total = lift('press', 'kg', { perSide: {} });
      await logged(total, 1, 40);
      expect(await suggested(lift('press', 'kg', { perSide: { weight: true } }))).toEqual({ weight: undefined, matched: false, excluded: 'weight' });
      expect(await suggested(lift('press', 'kg', { perSide: { amount: true } }))).toEqual({ weight: undefined, matched: false, excluded: 'amount' });
      expect(await suggested(lift('press', 'kg', { perSide: { weight: true, amount: true } }))).toEqual({ weight: undefined, matched: false, excluded: 'both' });
      expect(await suggested(lift('press', 'kg', { perSide: { weight: false } }))).toEqual({ weight: 42.5, matched: true });
    });

    it('goes by the name when nobody chose what is per side', async () => {
      await logged(lift('bent-over dumbbell row', 'kg'), 1, 16);
      expect(await suggested(lift('bent-over dumbbell row', 'kg', { perSide: { weight: true } }))).toEqual({ weight: 18.5, matched: true });
      expect(await suggested(lift('bent-over dumbbell row', 'kg', { perSide: {} }))).toEqual({ weight: undefined, matched: false, excluded: 'weight' });
    });

    it('uses an older week that counts the same way, and ignores sets that never count', async () => {
      await logged(lift('bench', 'kg', { perSide: { weight: true } }), 1, 20);
      await logged(lift('bench', 'kg', { perSide: {} }), 2, 60);
      expect(await suggested(lift('bench', 'kg', { perSide: { weight: true } }))).toEqual({ weight: 22.5, matched: true, excluded: 'weight' });
      // A warm-up, a set without reps and one that rounds to nothing leave no note.
      await logged(lift('curl', 'kg', { perSide: { weight: true } }), 1, 20, { reps: 12, type: 'warmup' });
      await logged(lift('curl', 'kg', { perSide: { weight: true } }), 1, 20, {});
      await logged(lift('curl', 'lb', { perSide: {} }), 1, 0.1);
      expect(await suggested(lift('curl', 'kg', { perSide: {} }))).toEqual({ weight: undefined, matched: true });
    });
  });

  it('copies a program with two goals set by hand for one set: the one chosen last', async () => {
    const p = await active();
    const squat = byName(p, 'dumbbell back squat');
    const plan = plansOf(p, squat.id, 2)[0]!;
    await db.setPlans.update(plan.id, { override: { weight: 70, reps: 8, propagate: false }, overrideAt: 500 });
    await db.setPlans.add({ ...plan, id: 'extra', override: { weight: 80, reps: 8, propagate: false }, overrideAt: 900 });
    for (const isTemplate of [false, true]) {
      const copy = (await loadProgram(await copyProgram(p.program.id, { name: 'copy', isTemplate })))!;
      const plans = plansOf(copy, byName(copy, 'dumbbell back squat').id, 2).sort((a, b) => a.setNumber - b.setNumber);
      expect(plans.map((x) => [x.setNumber, x.override?.weight])).toEqual([[1, 80], [2, undefined], [3, undefined]]);
    }
  });

  // What the source itself does with two such goals (neither follows overrideAt): see choicePerSet.
  it('shows both goals in the source until it is replanned, which keeps the first id', async () => {
    const p = await active();
    const squat = byName(p, 'dumbbell back squat');
    const plan = plansOf(p, squat.id, 2)[0]!;
    await db.setPlans.update(plan.id, { override: { weight: 70, reps: 8, propagate: false }, overrideAt: 500 });
    await db.setPlans.add({ ...plan, id: 'zzz', override: { weight: 80, reps: 8, propagate: false }, overrideAt: 900 });
    const weights = async () => plansOf(await active(), squat.id, 2).filter((x) => x.setNumber === 1).map((x) => x.override?.weight);
    expect(await weights()).toEqual([70, 80]);
    await regenerate(p.program.id);
    expect(await weights()).toEqual([70]);
  });

  it('tags a program (cleaned, none removes them)', async () => {
    const p = await active();
    await setProgramTags(p.program.id, [' Beginner ', 'beginner', 'Full Body']);
    expect((await db.programs.get(p.program.id))!.tags).toEqual(['beginner', 'full body']);
    await Promise.all([toggleProgramTag(p.program.id, 'a', true), toggleProgramTag(p.program.id, 'b', true), toggleProgramTag(p.program.id, 'beginner', false)]);
    expect((await db.programs.get(p.program.id))!.tags).toEqual(['full body', 'a', 'b']);
    await setProgramTags(p.program.id, []);
    expect((await db.programs.get(p.program.id))!.tags).toBeUndefined();
  });

  it('copies into a new program in this library, leaving the source as it was', async () => {
    const p = await active();
    const before = await loadProgram(p.program.id);
    const id = await copyProgram(p.program.id, { name: 'next', isTemplate: false, startWeights: { [byName(p, 'dumbbell back squat').id]: 50 } });
    expect(id).not.toBe(p.program.id);
    const next = (await loadProgram(id))!;
    expect(next.program.name).toBe('next');
    expect(next.exercises.map((e) => e.name).sort()).toEqual(p.exercises.map((e) => e.name).sort());
    expect(plansOf(next, byName(next, 'dumbbell back squat').id, 1).map((x) => x.goalWeight)).toEqual([50, 50, 50]);
    expect(await loadProgram(p.program.id)).toEqual(before);
  });

  it('copies a program fully planned: regenerating the copy writes nothing', async () => {
    const p = await active();
    const squat = byName(p, 'dumbbell back squat');
    await setGoalOverride(plansOf(p, squat.id, 2)[0]!.id, { weight: 70, reps: 8 }, 'week');
    await swap(byName(p, 'overhead press').id, 'arnold press', 30);
    for (const opts of [{ name: 'a', isTemplate: false }, { name: 'b', isTemplate: false, startWeights: { [squat.id]: 40 } }]) {
      const id = await copyProgram(p.program.id, opts);
      const plans = async () => await db.setPlans.where('programId').equals(id).toArray();
      const copied = await plans();
      await regenerate(id);
      expect(await plans()).toEqual(copied);
    }
  });

  it('keeps the cycle length when duplicating', async () => {
    const p = await active();
    await db.programs.update(p.program.id, { cycleWeeks: 2 });
    const copy = await copyProgram(p.program.id, { name: 'copy', isTemplate: false });
    expect((await db.programs.get(copy))!.cycleWeeks).toBe(2);
  });

  it("recommends start weights for what the copy will have: not a just-this-time exercise", async () => {
    const p = await active();
    const input = { name: 'cable fly', metric: 'weight_reps' as const, repRange: '10-12', defaultSets: 2, progression: { type: 'none' as const, increment: 0, unit: 'lb' as const }, restSeconds: 60 };
    await addExercise(p.days[0]!.id, input, { from: 1, until: 1 });
    const recs = await recommendationsFor(p.program.id, p.program.id);
    expect(recs.map((r) => r.exercise.name)).not.toContain('cable fly');
  });
});

describe('program states', () => {
  const statuses = async () => Object.fromEntries((await listPrograms()).map((e) => [e.program.name, e.after ? `${e.status} after ${e.after}` : e.status]));
  let first = '';
  beforeEach(async () => {
    first = (await active()).program.id;
  });

  // The rules themselves are in domain/programState.test.ts; these check the writes land.
  it('ends and reopens the phone-selected state without reclaiming a parentless tombstone', async () => {
    await db.programStates.update(first, { programId: undefined, deletedAt: 1 });
    const marker = await db.programStates.get(first);
    const state = { programId: first, status: 'active' as const, createdAt: 2, updatedAt: 3 };
    await db.programStates.bulkPut([{ ...state, id: 'z' }, { ...state, id: 'y' }]);
    const sibling = await db.programStates.get('y');
    await endProgram(first);
    expect(await statuses()).toEqual({ 'current program': 'ended' });
    expect(await db.programStates.get('z')).toMatchObject({ status: 'ended', createdAt: 2 });
    expect((await loadProgram(first))!.program.endedAt).toBeGreaterThan(0);
    await db.setPlans.clear();
    await regenerate(first);
    expect(await db.setPlans.count()).toBe(0);
    await reopenProgram(first);
    expect(await getActiveProgramId()).toBe(first);
    expect(await db.setPlans.count()).toBeGreaterThan(0);
    expect(await db.programStates.get(first)).toEqual(marker);
    expect(await db.programStates.get('y')).toEqual(sibling);
  });

  it('allocates an independent state when the program key belongs to another program', async () => {
    const other = await createFromTemplate({ ...TEST_TEMPLATE, programType: 'cardio' }, 'runs');
    await db.programStates.update(first, { programId: other, status: 'ended', endedAt: 5 });
    const foreign = await db.programStates.get(first);
    expect((await loadProgram(first))!.program.endedAt).toBeUndefined();
    await setActiveProgram(first);
    expect(await statuses()).toEqual({ 'current program': 'active', runs: 'ended' });
    await endProgram(first);
    expect(await db.programStates.get(first)).toEqual(foreign);
    expect(await db.programStates.where('programId').equals(first).toArray()).toMatchObject([{ status: 'ended' }]);
  });

  it('applies each action: make current, queue, take out of the queue, end, reopen', async () => {
    const b = await createFromTemplate(TEST_TEMPLATE, 'b');
    const c = await createFromTemplate(TEST_TEMPLATE, 'c');
    await setActiveProgram(b);
    expect(await statuses()).toEqual({ 'current program': 'inactive', b: 'active', c: 'inactive' });
    await queueNext(c);
    expect(await statuses()).toMatchObject({ c: `next after ${b}` });
    await setInactive(c);
    expect(await statuses()).toMatchObject({ c: 'inactive' });
    await queueNext(c);
    expect(await endProgram(b)).toBe(c);
    expect(await statuses()).toEqual({ 'current program': 'inactive', b: 'ended', c: 'active' });
    expect((await loadProgram(b))!.program.endedAt).toBeGreaterThan(0);
    await reopenProgram(b);
    expect(await statuses()).toMatchObject({ b: 'inactive' });
    await expect(queueNext(c)).rejects.toThrow("that's the active program");
  });

  it('reads two current programs of a type as one, and writes the loser down when something changes', async () => {
    const b = await createFromTemplate(TEST_TEMPLATE, 'b');
    const t = Date.now() + 1000;
    await db.programStates.put({ id: b, programId: b, status: 'active', createdAt: t, updatedAt: t }); // from another phone
    expect(await statuses()).toEqual({ 'current program': 'inactive', b: 'active' });
    await endProgram(b);
    expect(await getActiveProgramId()).toBeUndefined();
    expect((await db.programStates.get(first))!.status).toBe('inactive');
  });

  it('changing an active program type carries it into the new type', async () => {
    const runs = await createFromTemplate({ ...TEST_TEMPLATE, programType: 'cardio' }, 'runs');
    await setActiveProgram(runs);
    await setProgramType(first, 'cardio');
    expect((await getActivePrograms()).map((e) => e.program.name)).toEqual(['current program']);
    expect(await getActiveProgramId('cardio')).toBe(first);
    expect(await statuses()).toMatchObject({ runs: 'inactive' });
  });

  it('adds whole cycles, carrying the set counts on, and the program is complete only when its last week is logged', async () => {
    let p = await active();
    const squat = byName(p, 'dumbbell back squat');
    await changeSetCount(squat.id, 6, 1, 'week'); // 4 sets in week 6
    p = await active();
    expect(isProgramComplete(p)).toBe(false);
    for (const pl of p.plans.filter((x) => x.week === 6)) await logSet(pl.id, { weight: 50, reps: 10 });
    expect(isProgramComplete(await active())).toBe(true);

    await addCycles(first, 2);
    p = await active();
    expect(p.program).toMatchObject({ weeks: 18, cycleWeeks: 6 });
    expect(isProgramComplete(p)).toBe(false);
    expect(plansOf(p, squat.id, 12)).toHaveLength(4); // week 6's extra set, a cycle on
    expect(plansOf(p, squat.id, 13)).toHaveLength(3);
    await addCycles(first, 1);
    expect((await active()).program.weeks).toBe(24); // still 6-week cycles
    await expect(addCycles(first, 20)).rejects.toThrow('at most 104 weeks');
  });

  it('one active program per type: strength, cardio and mobility run side by side', async () => {
    const cardio = await createFromTemplate({ ...TEST_TEMPLATE, programType: 'cardio' }, 'runs');
    const mobility = await createFromTemplate({ ...TEST_TEMPLATE, programType: 'mobility' }, 'stretch');
    const strength2 = await createFromTemplate(TEST_TEMPLATE, 'strength 2');
    await setActiveProgram(cardio);
    await setActiveProgram(mobility);
    const names = async () => (await getActivePrograms()).map((e) => e.program.name);
    expect(await names()).toEqual(['current program', 'runs', 'stretch']);
    expect(await getActiveProgramId('cardio')).toBe(cardio);

    // A second strength program replaces only the strength one.
    await setActiveProgram(strength2);
    expect(await names()).toEqual(['strength 2', 'runs', 'stretch']);
    expect(await statuses()).toMatchObject({ 'current program': 'inactive' });

    // Queueing follows the active program of the same type; ending it starts that one only.
    const cardio2 = await createFromTemplate({ ...TEST_TEMPLATE, programType: 'cardio' }, 'runs 2');
    await queueNext(cardio2);
    expect((await listPrograms()).find((e) => e.program.id === cardio2)).toMatchObject({ status: 'next', after: cardio });
    expect(await endProgram(cardio)).toBe(cardio2);
    expect(await names()).toEqual(['strength 2', 'runs 2', 'stretch']);

    // An ended cardio program reopens as inactive: cardio already has one running.
    await reopenProgram(cardio);
    expect(await statuses()).toMatchObject({ runs: 'inactive' });

    // Changing an active program's type takes over that type.
    await setProgramType(mobility, 'cardio');
    expect(await names()).toEqual(['strength 2', 'stretch']);
    expect(await statuses()).toMatchObject({ 'runs 2': 'inactive', stretch: 'active' });
  });

  it("turns this phone's old active-program setting into the space's active program once", async () => {
    const b = await createFromTemplate(TEST_TEMPLATE, 'b');
    await db.programStates.clear();
    await db.settings.put({ key: ACTIVE_PROGRAM, value: b });
    await migrateActiveSetting();
    expect(await getActiveProgramId()).toBe(b);
    expect(await db.settings.get(ACTIVE_PROGRAM)).toBeUndefined();
    // An ended or missing program isn't made active.
    await endProgram(b);
    await db.settings.put({ key: ACTIVE_PROGRAM, value: b });
    await migrateActiveSetting();
    expect(await getActiveProgramId()).toBeUndefined();
  });
});

describe('saved templates', () => {
  it('are templates that are neither drafts nor deleted, never the one-offs program', async () => {
    const kept = await createProgram({ name: 'kept', weeks: 4, isTemplate: true });
    await createProgram({ name: 'draft template', weeks: 4, isTemplate: true, draft: true });
    const gone = await createProgram({ name: 'gone', weeks: 4, isTemplate: true });
    await deleteProgram(gone);
    await createProgram({ name: 'not a template', weeks: 4, isTemplate: false });
    await startOneOff({ name: 'hotel gym' });
    expect(await db.programs.get(ONE_OFFS_ID)).toBeDefined();
    expect((await listSavedTemplates()).map((p) => p.id)).toEqual([kept]);
  });
});

describe('drafts', () => {
  it('a draft is editable but stays out of the way until it is created', async () => {
    const before = await getActiveProgramId();
    const id = await createFromTemplate(TEST_TEMPLATE, 'next block', { draft: true });
    const draft = (await loadProgram(id))!;
    expect(draft.program.draft).toBe(true);
    expect(draft.plans.length).toBeGreaterThan(0); // planned like any program, so it can be edited
    expect(draft.currentWeek).toBe(1);
    expect((await listDrafts()).map((p) => p.id)).toEqual([id]);
    expect(await getActiveProgramId()).toBe(before);

    await finishDraft(id, false);
    expect((await db.programs.get(id))!.draft).toBeUndefined();
    expect(await listDrafts()).toEqual([]);
    expect(await getActiveProgramId()).toBe(before);
    await expect(finishDraft(id, true)).rejects.toThrow('no longer being set up');
  });

  it('creating can make it the active program; a copy can be a draft; discarding deletes it', async () => {
    const copy = await copyProgram((await active()).program.id, { name: 'copy', isTemplate: false, draft: true });
    expect((await db.programs.get(copy))!.draft).toBe(true);
    await finishDraft(copy, true);
    expect(await getActiveProgramId()).toBe(copy);

    const scrap = await createFromTemplate(TEST_TEMPLATE, 'scrap', { draft: true });
    await deleteProgram(scrap);
    expect(await listDrafts()).toEqual([]);
    expect(await getActiveProgramId()).toBe(copy);
  });

  it('a draft survives export and import checks', async () => {
    const id = await createFromTemplate(TEST_TEMPLATE, 'drafty', { draft: true });
    const data = parseExport(JSON.parse(JSON.stringify(await exportProgram(id))));
    expect(data.program.draft).toBe(true);
  });
});

describe('set types', () => {
  it("logs, changes and clears a set's type, and undo puts it back", async () => {
    const p = await active();
    const [s1] = plansOf(p, byName(p, 'dumbbell back squat').id, 1);
    const typeOf = async () => (await active()).logs.find((l) => l.setPlanId === s1!.id)?.type;
    await logSet(s1!.id, { weight: 40, reps: 10, type: 'warmup' });
    expect(await typeOf()).toBe('warmup');
    await logSet(s1!.id, { weight: 40, reps: 10, type: 'amrap' });
    expect(await typeOf()).toBe('amrap');
    const { undo } = await undoable(() => logSet(s1!.id, { weight: 40, reps: 10 }));
    expect(await typeOf()).toBeUndefined();
    await undo();
    expect(await typeOf()).toBe('amrap');
  });

  it("keeps an exercise's last set through edits, copies and export", async () => {
    const p = await active();
    const squat = byName(p, 'dumbbell back squat');
    const { id: _, programId: _p, dayId: _d, order: _o, weekSetCounts: _w, activeFromWeek: _a, createdAt: _c, updatedAt: _u, ...input } = squat;
    await updateExercise(squat.id, { ...input, lastSet: 'amrap' });
    const [s1] = plansOf(await active(), squat.id, 1);
    await logSet(s1!.id, { weight: 40, reps: 10, type: 'drop' });
    const copy = await loadProgram(await copyProgram(p.program.id, { name: 'copy', isTemplate: false }));
    expect(byName(copy!, squat.name).lastSet).toBe('amrap');
    const json = JSON.parse(JSON.stringify(await exportProgram(p.program.id))) as unknown;
    const imported = await loadProgram(await importProgram(parseExport(json)));
    expect(byName(imported!, squat.name).lastSet).toBe('amrap');
    expect(imported!.logs.map((l) => l.type)).toEqual(['drop']);
  });
});

describe('json export/import', () => {
  it('round-trips a program with logs under new ids', async () => {
    const p = await active();
    const squat = byName(p, 'dumbbell back squat');
    await logSet(plansOf(p, squat.id, 1)[0]!.id, { weight: 65, reps: 12 });
    const json = JSON.parse(JSON.stringify(await exportProgram(p.program.id))) as unknown;
    const id = await importProgram(parseExport(json));
    expect(id).not.toBe(p.program.id);
    const copy = await loadProgram(id);
    expect(copy?.exercises.map((e) => e.name).sort()).toEqual(p.exercises.map((e) => e.name).sort());
    expect(copy?.logs).toHaveLength(1);
    expect(copy?.plans).toHaveLength((await active()).plans.length);
  });

  it('round-trips an exercise logged as a timer', async () => {
    const p = await active();
    const timer = { blocks: [{ kind: 'work' as const, time: 40, label: 'burpees' }, { kind: 'rest' as const, time: 20 }], repeat: 3, restBetween: 60 };
    await addExercise(p.days[0]!.id, {
      name: 'finisher',
      metric: 'interval',
      repRange: '1',
      defaultSets: 1,
      progression: { type: 'none', increment: 0, unit: 'lb' },
      restSeconds: 60,
      timer,
    });
    const json = JSON.parse(JSON.stringify(await exportProgram(p.program.id))) as unknown;
    const copy = await loadProgram(await importProgram(parseExport(json)));
    expect(copy?.exercises.find((e) => e.name === 'finisher')).toMatchObject({ metric: 'interval', timer });
  });

  it('round-trips the deletion markers a deleted account leaves', async () => {
    const p = await active();
    const squat = byName(p, 'dumbbell back squat');
    const plan = plansOf(p, squat.id, 1)[0]!;
    // What the server leaves of a deleted member's records: ids and timestamps, no name or values.
    const marker = { programId: p.program.id, createdAt: 1, updatedAt: 5, deletedAt: 5 };
    await db.exercises.put({ ...marker, id: 'gone-ex', dayId: squat.dayId } as never);
    await db.setLogs.put({ ...marker, id: 'gone-log', exerciseId: squat.id, setPlanId: plan.id, week: 1 } as never);
    const json = JSON.parse(JSON.stringify(await exportProgram(p.program.id))) as unknown;
    const copy = await loadProgram(await importProgram(parseExport(json)));
    expect(copy?.exercises.map((e) => e.name).sort()).toEqual(p.exercises.map((e) => e.name).sort());
    expect(copy?.archived.map((e) => e.name)).not.toContain(undefined);
    expect(copy?.logs).toHaveLength(0);
  });

  it('rejects a record the sync rules would refuse', async () => {
    const p = await active();
    const json = JSON.parse(JSON.stringify(await exportProgram(p.program.id))) as { exercises: { name: unknown }[] };
    json.exercises[0]!.name = 42;
    expect(() => parseExport(json)).toThrow(/an exercise is malformed/);
  });

  it('rejects files that are not exports', () => {
    expect(() => parseExport({ hello: 'world' })).toThrow(/not a workout guy export/);
    expect(() => parseExport({ format: 'liftlog-backup', version: 1, spaces: [], account: {} })).toThrow("that's a full backup: restore it from account → restore");
  });
});
