import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { exportProgram, importProgram, parseExport, type ProgramExport } from '../../src/db/io';
import { addDay, addExercise, changeSetCount, createProgram, logSet, recommendationsFor, removeSet } from '../../src/db/repo';
import { undoable } from '../../src/db/undo';
import { effectiveGoal, goalValues, setCountForWeek, setStatus } from '../../src/domain/goals';
import { countsAsWork, judgedAgainstGoal, plannedType, typeOf } from '../../src/domain/setTypes';
import { buildHistories } from '../../src/domain/stats';
import { blankExercise } from '../../src/ui/screens/ExerciseForm';

const dir = process.env.SET_TYPE_REPLAY_DIR;

// IDs and clock times belong to each database. Follow the actual references
// and compare the live slots after Swift undo and each real file import.
function observe(file: ProgramExport) {
  const { program, exercises, days, setLogs, setPlans } = file;
  const ex = exercises.find(e => e.metric === 'weight_reps')!;
  const logs = setLogs.filter(l => l.deletedAt === undefined);
  expect(logs).toHaveLength(5);
  const history = [...buildHistories({ programs: [program], days, exercises, logs, workouts: [] }).values()][0]!;
  const { top, volume } = history.sessions[0]!;
  const plans = setPlans.filter(p => p.deletedAt === undefined)
    .sort((a, b) => a.week - b.week || a.setNumber - b.setNumber);
  const slots = plans.map(p => {
    const movement = exercises.find(e => e.id === p.exerciseId)!;
    const l = logs.find(l => l.setPlanId === p.id);
    if (l) expect(l.exerciseId).toBe(movement.id);
    return { name: movement.name, week: p.week, set: p.setNumber, goal: effectiveGoal(p), planned: plannedType(movement, p, plans),
      type: typeOf(movement, p, plans, l), status: setStatus(movement.metric, effectiveGoal(p), l),
      actual: l && [l.actualWeight, l.actualReps, l.type, l.done] };
  });
  slots.sort((a, b) => a.name.localeCompare(b.name));
  return { last: ex.lastSet, counts: ex.weekSetCounts, slots, top, volume };
}

it.skipIf(!dir)('compares independently logged set types, drop prefill, progression and history through liftlog v1', async () => {
  const id = await createProgram({ name: 'Volume', weeks: 2, isTemplate: false });
  const day = await addDay(id, 'Push', 'strength');
  const exercise = await addExercise(day, { ...blankExercise('kg'), name: 'Bench press',
    defaultSets: 3, repRange: '8-12', startWeight: 100, lastSet: 'amrap' });
  // Keep the week current, as in e2e/set-types. A fully completed
  // week is already frozen by web regenerate before changeSetCount.
  const other = await addExercise(day, { ...blankExercise('kg'), metric: 'reps_only', name: 'Chin-up',
    defaultSets: 1, repRange: '8-12', lastSet: 'amrap' });
  const seed = await exportProgram(id);
  const plans = seed.setPlans.filter(p => p.week === 1 && p.exerciseId === exercise).sort((a, b) => a.setNumber - b.setNumber);
  await logSet(plans[0]!.id, { weight: 150, reps: 2, type: 'warmup' });
  await logSet(plans[1]!.id, { weight: 100, reps: 12, type: 'failure' });
  const last = plans[2]!;
  await logSet(last.id, { weight: 103, reps: 15, type: plannedType(seed.exercises.find(e => e.id === exercise)!, last, plans) });
  await changeSetCount(exercise, 1, 1, 'week');
  const appended = await exportProgram(id);
  const slot = appended.setPlans.find(p => p.week === 1 && p.setNumber === 4)!;
  const previous = appended.setLogs.find(l => l.setPlanId === last.id)!.actualWeight;
  const { weight } = goalValues(appended.exercises.find(e => e.id === exercise)!, slot, undefined, { previous, type: 'drop' });
  await logSet(slot.id, { weight, reps: 4, type: 'drop' });
  await logSet(seed.setPlans.find(p => p.exerciseId === other && p.week === 1)!.id, {}, false);
  const web = observe(await exportProgram(id));
  expect(web.volume).toBe(3065);
  expect(web.top).toEqual({ weight: 103, reps: 15 });
  const rows = web.slots.filter(s => s.week === 1);
  const done = rows.filter(s => s.actual?.[3]);
  const native = JSON.parse(readFileSync(join(dir!, 'history.json'), 'utf8'));
  expect(native).toStrictEqual({
    rows: rows.map(({ name, set, type, status }) => ({ name, set, type: type ?? null, status })),
    work: done.filter(s => countsAsWork(s.type)).length,
    judged: done.filter(s => judgedAgainstGoal(s.type)).length,
    volume: web.volume, top: web.top, recommendation: (await recommendationsFor(id, id))[0]!.rec?.weight,
  });
  const file = parseExport(JSON.parse(readFileSync(join(dir!, 'native.json'), 'utf8')));
  expect(observe(file)).toStrictEqual(web);
  const imported = await importProgram(file);
  expect(observe(await exportProgram(imported))).toStrictEqual(web);
  for (const key of [id, imported]) expect((await recommendationsFor(key, key))[0]!.rec?.weight).toBe(105.5);
});

it.skipIf(!dir)('appends after the last live number when web archives a logged middle set', async () => {
  const id = await createProgram({ name: 'Volume', weeks: 2, isTemplate: false });
  const day = await addDay(id, 'Push', 'strength');
  const exercise = await addExercise(day, { ...blankExercise('kg'), name: 'Bench press',
    defaultSets: 3, repRange: '8-12', startWeight: 100 });
  await addExercise(day, { ...blankExercise('kg'), metric: 'reps_only', name: 'Chin-up',
    defaultSets: 1, repRange: '8-12', lastSet: 'amrap' });
  const before = (await exportProgram(id)).setPlans.filter(p => p.week === 1 && p.exerciseId === exercise);
  for (const p of before.sort((a, b) => a.setNumber - b.setNumber)) {
    await logSet(p.id, { weight: p.setNumber === 3 ? 103 : 100, reps: p.setNumber === 2 ? 10 : 12 });
  }
  const middle = before[1]!;
  await removeSet(middle.id, 'week');
  const reduced = await exportProgram(id);
  expect(reduced.setPlans.find(p => p.id === middle.id)?.deletedAt).toBeDefined();
  expect(setCountForWeek(reduced.exercises.find(e => e.id === exercise)!, 1)).toBe(2);
  await changeSetCount(exercise, 1, 1, 'week');
  const file = await exportProgram(id);
  const ex = file.exercises.find(e => e.id === exercise)!;
  const plans = file.setPlans.filter(p => p.week === 1 && p.exerciseId === exercise && p.deletedAt === undefined)
    .sort((a, b) => a.setNumber - b.setNumber);
  const slot = plans.find(p => !file.setLogs.some(l => l.setPlanId === p.id))!;
  const previous = file.setLogs.find(l => l.setPlanId === before[2]!.id)!.actualWeight;
  const { weight } = goalValues(ex, slot, undefined, { previous, type: 'drop' });
  const first = await undoable(() => logSet(slot.id, { weight, reps: 4, type: 'drop' }));
  await first.undo();
  // A sibling correction also regenerates the open sparse slot. The web
  // logger remembers appended drops by ID while this screen stays mounted.
  await logSet(before[0]!.id, { weight: 100, reps: 12, type: 'failure' });
  const reopened = await exportProgram(id);
  const open = reopened.setPlans.find(p => p.id === slot.id && p.deletedAt === undefined)!;
  expect(reopened.setLogs.some(l => l.setPlanId === open.id && l.deletedAt === undefined)).toBe(false);
  const prefill = goalValues(ex, open, undefined, { previous, type: 'drop' });
  await logSet(open.id, { weight: prefill.weight, reps: 4, type: 'drop' });
  const final = await exportProgram(id);
  const logs = final.setLogs.filter(l => l.deletedAt === undefined);
  const live = final.setPlans.filter(p => p.exerciseId === exercise && p.week === 1 && p.deletedAt === undefined)
    .map(p => p.setNumber).sort((a, b) => a - b);
  const count = setCountForWeek(final.exercises.find(e => e.id === exercise)!, 1);
  const drop = logs.find(l => l.setPlanId === open.id)!;
  const nextGoal = final.setPlans.find(p => p.exerciseId === exercise && p.week === 2
    && p.setNumber === 1 && p.deletedAt === undefined)!.goalWeight;
  expect(JSON.parse(readFileSync(join(dir!, 'sparse.json'), 'utf8'))).toStrictEqual({
    count, live, number: open.setNumber, previous, nextGoal,
    weight: drop.actualWeight, type: drop.type, archivedReps: logs.find(l => l.setPlanId === middle.id)!.actualReps,
  });
});
