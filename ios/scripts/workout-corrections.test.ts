import 'fake-indexeddb/auto';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { earlierNote, setExerciseNote } from '../../src/db/notes';
import { addDay, addExercise, changeSetCount, clearLog, createProgram, loadProgram, logSet } from '../../src/db/repo';
import { loadStatsInput } from '../../src/db/stats';
import { swap } from '../../src/db/swap';
import { historyFor, quickFills, searchHistories, weightIn } from '../../src/domain/history';
import { buildHistories } from '../../src/domain/stats';

// Independent web replay for #121 item 3 (ios/docs/workout-corrections.md). Synthetic offline
// data only. The same steps run through SQLite in WorkoutKitTests/WorkoutCorrectionTests.swift
// and the pure rules in WorkoutDomainTests/CorrectionRuleTests.swift, which assert these values.

beforeEach(async () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(100);
  await db.delete();
  await db.open();
});
afterEach(() => {
  vi.useRealTimers();
});

async function seed(weeks = 3) {
  const program = await createProgram({ name: 'Strength', weeks, isTemplate: false });
  const day = await addDay(program, 'Push', 'strength');
  const press = await addExercise(day, {
    name: 'Press', metric: 'weight_reps', defaultSets: 3, repRange: '8-12', startWeight: 60, restSeconds: 0,
    progression: { type: 'double_progression', unit: 'kg', increment: 2 },
  });
  return { program, day, press };
}

async function counts(program: string, exercise: string, weeks = 3) {
  const full = (await loadProgram(program))!;
  return Array.from({ length: weeks }, (_, i) => full.plans.filter((p) => p.exerciseId === exercise && p.week === i + 1).length);
}

async function plan(program: string, exercise: string, week: number, set: number) {
  const full = (await loadProgram(program))!;
  return full.plans.find((p) => p.exerciseId === exercise && p.week === week && p.setNumber === set)!;
}

it('changes sets for one week or that week and later weeks', async () => {
  const { program, press } = await seed();
  await changeSetCount(press, 1, 1, 'week');
  expect((await db.exercises.get(press))!.weekSetCounts).toEqual({ 1: 4 });
  expect(await counts(program, press)).toEqual([4, 3, 3]);
  await changeSetCount(press, 1, -1, 'week');
  expect((await db.exercises.get(press))!.weekSetCounts).toEqual({});
  await changeSetCount(press, 2, -1, 'future');
  expect((await db.exercises.get(press))!.weekSetCounts).toEqual({ 2: 2, 3: 2 });
  expect(await counts(program, press)).toEqual([3, 2, 2]);
  // Back to the default drops the entry.
  await changeSetCount(press, 2, 1, 'week');
  expect((await db.exercises.get(press))!.weekSetCounts).toEqual({ 3: 2 });
  await changeSetCount(press, 1, -1, 'future');
  expect((await db.exercises.get(press))!.weekSetCounts).toEqual({ 1: 2, 2: 2, 3: 1 });
});

it('corrects a logged set in place and clears it', async () => {
  const { program, press } = await seed();
  const first = await plan(program, press, 1, 1);
  vi.setSystemTime(200);
  await logSet(first.id, { weight: 60, reps: 10 });
  const logged = (await db.setLogs.toArray())[0]!;
  vi.setSystemTime(220);
  await logSet(first.id, { weight: 62.5, reps: 8 });
  const [edited, ...others] = await db.setLogs.toArray();
  expect(others).toEqual([]);
  expect(edited).toMatchObject({ id: logged.id, date: 200, actualWeight: 62.5, actualReps: 8, done: true });
  expect(edited!.type).toBeUndefined();
  // A skip becomes done with every actual rewritten.
  await logSet(first.id, {}, false);
  await logSet(first.id, { time: 45, type: 'failure' });
  expect(await db.setLogs.get(logged.id)).toMatchObject({ done: true, actualTime: 45, type: 'failure' });
  expect((await db.setLogs.get(logged.id))!.actualWeight).toBeUndefined();
  await clearLog(first.id);
  expect((await loadProgram(program))!.logs).toEqual([]);
});

it('keeps the original date and ID when correcting an AMRAP result', async () => {
  const { program } = await seed();
  const day = await addDay(program, 'Circuit', 'strength');
  const timer = { repeat: 1, restBetween: 0, blocks: [{ kind: 'amrap' as const, time: 480 }] };
  const exercise = await addExercise(day, {
    name: 'Morning circuit', metric: 'interval', defaultSets: 1, repRange: 'AMRAP 8 min',
    restSeconds: 0, timer, progression: { type: 'double_progression', unit: 'kg', increment: 2.5 },
  });
  const first = await plan(program, exercise, 1, 1);
  vi.setSystemTime(150);
  await logSet(first.id, {}, false);
  const [skipped] = await db.setLogs.toArray();
  vi.setSystemTime(175);
  await logSet(first.id, { rounds: 4, reps: 2 });
  const [actual] = await db.setLogs.toArray();
  expect(actual).toMatchObject({ id: skipped!.id, date: 150, actualRounds: 4, actualReps: 2, done: true });
  expect(actual!.type).toBeUndefined();
  vi.setSystemTime(60200);
  await logSet(first.id, { rounds: 5, reps: 0 });
  expect(await db.setLogs.get(skipped!.id)).toMatchObject({ date: 150, actualRounds: 5, actualReps: 0 });
  expect((await loadProgram(program))!.exercises.find(ex => ex.id === exercise)?.timer).toEqual(timer);
});

it('replaces an exercise from the next open week and keeps history with the original', async () => {
  const { program, press } = await seed();
  await logSet((await plan(program, press, 1, 1)).id, { weight: 60, reps: 10 });
  vi.setSystemTime(300);
  const replacement = await swap(press, ' Incline press ', 50);
  const original = (await db.exercises.get(press))!;
  const added = (await db.exercises.get(replacement))!;
  expect(original).toMatchObject({ activeUntilWeek: 1, replacedById: replacement });
  expect(added).toMatchObject({ name: 'Incline press', activeFromWeek: 2, startWeight: 50 });
  expect(await counts(program, press)).toEqual([3, 0, 0]);
  expect(await counts(program, replacement)).toEqual([0, 3, 3]);
  expect((await loadProgram(program))!.logs.map((l) => l.exerciseId)).toEqual([press]);
});

it('renames an unlogged exercise in place', async () => {
  const { program, press } = await seed();
  expect(await swap(press, 'Dumbbell press')).toBe(press);
  expect((await loadProgram(program))!.exercises.map((e) => e.name)).toEqual(['Dumbbell press']);
});

it('finds the note from an earlier week', async () => {
  const { press } = await seed();
  await setExerciseNote(press, 1, ' Elbows in ');
  expect(await earlierNote(press, 1)).toBeUndefined();
  expect(await earlierNote(press, 2)).toMatchObject({ text: 'Elbows in', week: 1, programName: undefined });
});

it('fills the last and best weights and finds names done before', async () => {
  const { program, press } = await seed();
  vi.setSystemTime(100);
  await logSet((await plan(program, press, 1, 1)).id, { weight: 60, reps: 10 });
  vi.setSystemTime(101);
  await logSet((await plan(program, press, 1, 2)).id, { weight: 62, reps: 8 });
  vi.setSystemTime(200);
  await logSet((await plan(program, press, 2, 1)).id, { weight: 60, reps: 12 });
  const histories = buildHistories(await loadStatsInput());
  const history = historyFor(histories, ' press ', 'weight_reps')!;
  expect(quickFills(history, 'kg').map(({ weight, reps }) => [weight, reps])).toEqual([[60, 12], [62, 8]]);
  expect(quickFills(history, 'lb').map(({ weight }) => weight)).toEqual([132, 137]);
  expect(weightIn(135, 'lb', 'kg')).toBe(61);
  expect(weightIn(100, 'kg', 'lb')).toBe(220);
  // Outside the library the key is the name alone, so callers check the metric.
  expect(historyFor(histories, 'Press', 'reps_only')).toBe(history);
  expect(historyFor(histories, '  ', 'weight_reps')).toBeUndefined();
  expect(searchHistories(histories.values(), '  PRESS ', 3).map((h) => h.name)).toEqual(['Press']);
  expect(searchHistories(histories.values(), 'squat', 3)).toEqual([]);
});
