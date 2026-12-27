import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { startOneOff } from '../../src/db/oneOff';
import { loadStatsInput } from '../../src/db/stats';
import { parseBackup } from '../../src/domain/backup';
import { historyFor, quickFills } from '../../src/domain/history';
import { plannedType } from '../../src/domain/setTypes';
import type { Exercise, SetLog, SetPlan } from '../../src/domain/types';
import { exportProgram, importProgram, parseExport, type ProgramExport } from '../../src/db/io';
import { addDay, addExercise, clearGoalOverride, createProgram, logSet, setGoalOverride, setSupersetWithNext } from '../../src/db/repo';
import { actualsFor, goalValues } from '../../src/domain/goals';
import { defaultRange } from '../../src/domain/library';
import { buildHistories, recordsOf } from '../../src/domain/stats';
import { isValidRecord } from '../../src/domain/validate';
import { blankExercise } from '../../src/ui/screens/ExerciseForm';

// IDs change on each import. Compare every slot by exercise, week and
// set number, including absent vs zero fields, across the real file boundary.
function observations(file: ProgramExport) {
  const { program, exercises, days, setPlans, setLogs, workouts } = file;
  const histories = buildHistories({ programs: [program], exercises, days, logs: setLogs, workouts: workouts ?? [] });
  const history = [...histories.values()].find(h => h.metric === 'reps_only')!;
  expect(history.sessions).toHaveLength(1);
  expect(history.sessions[0]!.mostReps).toBe(17);
  expect(history.sessions[0]!.sets.map(s => s.reps)).toEqual([0, 17]);
  expect(setLogs).toHaveLength(4);
  expect(setPlans).toHaveLength(8);
  for (const log of setLogs) expect(isValidRecord('setLogs', log)).toBe(true);
  return exercises.sort((a, b) => a.order - b.order).map(ex => {
    const plans = setPlans.filter(p => p.exerciseId === ex.id).sort((a, b) => a.week - b.week || a.setNumber - b.setNumber);
    const slots = plans.map(p => {
      const log = setLogs.find(l => l.setPlanId === p.id);
      expect(isValidRecord('setPlans', p)).toBe(true);
      if (log) expect(log.exerciseId).toBe(ex.id);
      const { week, setNumber, goalWeight, goalReps, override } = p;
      const actual = log && { done: log.done, weight: log.actualWeight, reps: log.actualReps,
        time: log.actualTime, rounds: log.actualRounds, type: log.type };
      return { week, setNumber, goalWeight, goalReps, override, actual };
    });
    return { name: ex.name, metric: ex.metric, startWeight: ex.startWeight, bar: ex.bar, repRange: ex.repRange, slots };
  });
}

afterEach(() => { vi.useRealTimers(); });

it('replays mixed logging through the web repository and reimports the Swift result', async () => {
  const directory = process.env.REPS_REPLAY_DIR;
  if (!directory) throw new Error('Set REPS_REPLAY_DIR as described in ios/README.md.');
  await db.delete();
  await db.open();
  vi.useFakeTimers({ toFake: ['Date'], now: 1_800_000_000_000 });
  const id = await createProgram({ name: 'Mixed', weeks: 2, isTemplate: false });
  const day = await addDay(id, 'Day', 'strength');
  const reps = await addExercise(day, { ...blankExercise('kg'), name: 'Push-up', metric: 'reps_only',
    repRange: defaultRange('reps_only') });
  const row = await addExercise(day, { ...blankExercise('kg'), name: 'Row', startWeight: 20, defaultSets: 1 });
  const seed = await exportProgram(id);
  if (process.env.REPS_STAGE === 'seed') writeFileSync(join(directory, 'web.json'), JSON.stringify(seed));
  const ex = seed.exercises.find(e => e.id === reps)!;
  const slot = (set: number, week = 1) => seed.setPlans.find(p => p.exerciseId === reps && p.week === week && p.setNumber === set)!;
  const values = goalValues(ex, slot(1), 42);
  expect(values.reps).toBe(15);
  expect(actualsFor(ex, { ...values, reps: 0 })).toStrictEqual({ reps: 0 });
  await setGoalOverride(slot(1, 2).id, { reps: 7 }, 'week');
  await setGoalOverride(slot(1).id, { reps: 0 }, 'future');
  expect((await db.setPlans.get(slot(1, 2).id))!.goalReps).toBe(0);
  await clearGoalOverride(slot(1).id);
  expect((await db.setPlans.get(slot(1, 2).id))!.goalReps).toBe(15);
  await setGoalOverride(slot(1).id, { reps: 10 }, 'future');
  await logSet(slot(1).id, actualsFor(ex, { ...values, reps: 0 }));
  vi.advanceTimersByTime(10);
  await logSet(slot(2).id, actualsFor(ex, { ...values, reps: 17 }));
  await logSet(slot(3).id, {}, false);
  await logSet(seed.setPlans.find(p => p.exerciseId === row && p.week === 1)!.id, { weight: 20, reps: 12 });
  const web = observations(await exportProgram(id));
  if (process.env.REPS_STAGE === 'seed') return;
  const file = parseExport(JSON.parse(readFileSync(join(directory, 'swift.json'), 'utf8')));
  const imported = await importProgram(file);
  expect(observations(await exportProgram(imported))).toStrictEqual(web);
});

// Create independently on both platforms. Normalize IDs through actual
// relationships. Omitted, false and zero prescription values remain distinct.
function prescription(ex: Exercise) {
  const { name, metric, order, defaultSets, repRange, progression, restSeconds, startWeight, bar,
    activeFromWeek, activeUntilWeek, weekSetCounts, perSide, lastSet, notes } = ex;
  return { name, metric, order, defaultSets, repRange, progression, restSeconds, startWeight, bar,
    activeFromWeek, activeUntilWeek, weekSetCounts, perSide, lastSet, notes };
}

function mixedProgram(file: ProgramExport) {
  const { program, days, exercises, setPlans, setLogs } = file;
  expect(days).toHaveLength(1);
  expect(exercises).toHaveLength(3);
  expect(setPlans).toHaveLength(10);
  expect(setLogs).toHaveLength(5);
  const ordered = [...exercises].sort((a, b) => a.order - b.order);
  expect(ordered[0]!.supersetId).toBeTruthy();
  expect(ordered[1]!.supersetId).toBe(ordered[0]!.supersetId);
  expect(ordered[2]!.supersetId).toBeUndefined();
  const rows = ordered.map(ex => {
    expect(isValidRecord('exercises', ex)).toBe(true);
    expect(ex.dayId).toBe(days[0]!.id);
    expect(ex.programId).toBe(program.id);
    const group = ex.supersetId && ordered.filter(e => e.supersetId === ex.supersetId).map(e => e.order);
    const plans = setPlans.filter(p => p.exerciseId === ex.id).sort((a, b) => a.week - b.week || a.setNumber - b.setNumber);
    expect(plans).toHaveLength(ex.defaultSets * 2);
    const slots = plans.map(p => {
      expect(isValidRecord('setPlans', p)).toBe(true);
      expect(p.programId).toBe(program.id);
      const logs = setLogs.filter(l => l.setPlanId === p.id);
      expect(logs).toHaveLength(p.week === 1 ? 1 : 0);
      const log = logs[0];
      if (log) {
        expect(isValidRecord('setLogs', log)).toBe(true);
        expect(log.programId).toBe(program.id);
        expect(log.exerciseId).toBe(ex.id);
        expect(log.week).toBe(p.week);
      }
      const { week, setNumber, goalWeight, goalReps, goalTime, override } = p;
      return { week, setNumber, goalWeight, goalReps, goalTime, override, actual: log && {
        done: log.done, weight: log.actualWeight, reps: log.actualReps, time: log.actualTime,
        rounds: log.actualRounds, type: log.type,
      } };
    });
    return { ...prescription(ex), group, slots };
  });
  const day = days[0]!;
  expect(day.programId).toBe(program.id);
  expect(isValidRecord('programs', program)).toBe(true);
  expect(isValidRecord('days', day)).toBe(true);
  return {
    program: { name: program.name, weeks: program.weeks, type: program.type, isTemplate: program.isTemplate,
      notes: program.notes, draft: program.draft, endedAt: program.endedAt, cycleWeeks: program.cycleWeeks },
    day: { name: day.name, type: day.type, order: day.order, notes: day.notes },
    rows,
  };
}

const seedOnly = process.env.REPS_STAGE === 'seed';
function fromPhone(name: string) {
  return JSON.parse(readFileSync(join(process.env.REPS_REPLAY_DIR!, name + '.json'), 'utf8'));
}

it('compares the phone creation path with a separately authored web superset', async () => {
  await db.delete();
  await db.open();
  vi.useFakeTimers({ toFake: ['Date'], now: 1_800_000_000_000 });
  const program = await createProgram({ name: 'From phone', weeks: 2, isTemplate: false });
  const day = await addDay(program, 'Mixed', 'strength');
  const w = await addExercise(day, { ...blankExercise('lb'), name: 'Custom move', defaultSets: 2,
    progression: { type: 'fixed_increment', unit: 'lb', increment: 5 }, startWeight: 0, restSeconds: 0 });
  const r = await addExercise(day, { ...blankExercise('kg'), name: 'Custom move', metric: 'reps_only',
    repRange: defaultRange('reps_only'), defaultSets: 2, perSide: { amount: true }, restSeconds: 75,
    lastSet: 'amrap', notes: 'Steady' });
  await setSupersetWithNext(w, true);
  vi.advanceTimersByTime(10);
  const head = await addExercise(day, { ...blankExercise('lb'), name: 'CUSTOM  Move', defaultSets: 1,
    metric: 'reps_only', repRange: defaultRange('reps_only') });
  const { exercises, setPlans } = await exportProgram(program);
  const rep = exercises.find(e => e.id === r)!;
  const slot = (id: string, n: number) => setPlans.find(p => p.exerciseId === id && p.week === 1 && p.setNumber === n)!;
  await setGoalOverride(slot(r, 2).id, { reps: 0 }, 'future');
  await logSet(slot(w, 1).id, { weight: 20, reps: 80 });
  vi.advanceTimersByTime(10);
  await logSet(slot(r, 1).id, { reps: 8 });
  await logSet(slot(w, 2).id, {}, false);
  const final = (await db.setPlans.get(slot(r, 2).id))!;
  const values = goalValues(rep, final, 42);
  await logSet(final.id, { ...actualsFor(rep, values), type: plannedType(rep, final, setPlans) });
  await logSet(slot(head, 1).id, {}, false);
  const history = historyFor(buildHistories(await loadStatsInput()), 'Custom move', 'reps_only')!;
  expect(history.name).toBe('CUSTOM  Move');
  expect(quickFills(history, 'kg')).toEqual([{ label: 'last 8 reps', reps: 8 }, { label: 'best 80 reps', reps: 80 }]);
  const reference = mixedProgram(await exportProgram(program));
  if (seedOnly) return;
  const phone = parseExport(fromPhone('native'));
  expect(mixedProgram(phone)).toStrictEqual(reference);
  expect(mixedProgram(await exportProgram(await importProgram(phone)))).toStrictEqual(reference);
});

it('repeats a legacy one-off with preserved load metadata and weightless actuals', async () => {
  await db.delete();
  await db.open();
  const first = await startOneOff({ name: 'A' });
  await addExercise(first, { ...blankExercise('kg'), name: 'Legacy', metric: 'reps_only', defaultSets: 1,
    progression: { type: 'double_progression', increment: 2, unit: 'kg' }, restSeconds: 60,
    startWeight: 20, bar: 'ez' });
  const second = await startOneOff({ name: 'Repeat', from: first });
  const copy = (await db.exercises.where('dayId').equals(second).first())!;
  expect(copy.startWeight).toBe(20);
  expect(copy.bar).toBe('ez');
  const plan = (await db.setPlans.where('exerciseId').equals(copy.id).first())!;
  const actual = actualsFor(copy, { ...goalValues(copy, plan, 20), reps: 0 });
  await logSet(plan.id, actual);
  expect(actual).toStrictEqual({ reps: 0 });
  if (seedOnly) return;
  const { backup, skipped } = parseBackup(fromPhone('legacy'), Date.now());
  expect(Object.values(skipped).every(count => count === 0)).toBe(true);
  const rows = backup.spaces[0]!.records;
  const repeated = (rows.exercises as Exercise[]).find(e => e.dayId !== 'd')!;
  expect(prescription(repeated)).toStrictEqual(prescription(copy));
  const saved = (rows.setPlans as SetPlan[]).find(p => p.exerciseId === repeated.id)!;
  expect(saved.goalWeight).toBeUndefined();
  expect(saved.goalReps).toBe(plan.goalReps);
  const log = (rows.setLogs as SetLog[]).find(l => l.setPlanId === saved.id)!;
  expect(log.actualWeight).toBeUndefined();
  expect(log.actualReps).toBe(actual.reps);
});

it.runIf(!seedOnly)('checks reverse ordering, alias collisions, live filters and fills through loadStatsInput', async () => {
  await db.delete();
  await db.open();
  const { backup, skipped } = parseBackup(fromPhone('history'), Date.now());
  expect(Object.values(skipped).every(count => count === 0)).toBe(true);
  const rows = backup.spaces[0]!.records;
  for (const kind of ['programs', 'days', 'exercises', 'setLogs'] as const) await db.table(kind).bulkPut(rows[kind]!);
  const histories = buildHistories(await loadStatsInput());
  const result = ['other', 'pushups'].map(name => {
    const h = historyFor(histories, name, 'reps_only')!;
    const fills = quickFills(h, 'kg');
    return { key: h.key, name: h.name, metric: h.metric,
      sessions: [...h.sessions].reverse().map(session => session.sets.map(s => s.reps)),
      record: recordsOf(h).mostReps?.reps ?? null,
      last: fills.find(f => f.label.startsWith('last '))?.reps ?? null,
      best: fills.find(f => f.label.startsWith('best '))?.reps ?? null };
  });
  expect(fromPhone('history-results')).toStrictEqual(result);
});

// Exercise the same normalized file graph with a native timed prescription,
// and independently with an unlogged file created by the web repository.
it('compares timed creation and import including a linked mixed day', async () => {
  await db.delete();
  await db.open();
  vi.useFakeTimers({ toFake: ['Date'], now: 1_800_000_000_000 });
  const program = await createProgram({ name: 'Timed', weeks: 2, isTemplate: false });
  const day = await addDay(program, 'Mixed', 'strength');
  const hold = await addExercise(day, { ...blankExercise('kg'), name: 'Hold', metric: 'time',
    repRange: defaultRange('time'), perSide: { amount: true }, lastSet: 'failure', notes: 'Steady' });
  const reps = await addExercise(day, { ...blankExercise('kg'), name: 'Chin-up', metric: 'reps_only',
    repRange: defaultRange('reps_only'), defaultSets: 1 });
  await setSupersetWithNext(hold, true);
  const row = await addExercise(day, { ...blankExercise('kg'), name: 'Row', defaultSets: 1, startWeight: 20 });
  const seed = await exportProgram(program);
  if (seedOnly) writeFileSync(join(process.env.REPS_REPLAY_DIR!, 'timed-web.json'), JSON.stringify(seed));
  const ex = seed.exercises.find(e => e.id === hold)!;
  const slot = (id: string, n: number, week = 1) =>
    seed.setPlans.find(p => p.exerciseId === id && p.week === week && p.setNumber === n)!;
  const values = goalValues(ex, slot(hold, 1), 42);
  expect(values.time).toBe(45);
  expect(actualsFor(ex, { ...values, time: 0 })).toStrictEqual({ time: 0 });
  await setGoalOverride(slot(hold, 1, 2).id, { time: 7 }, 'week');
  await setGoalOverride(slot(hold, 1).id, { time: 0 }, 'future');
  expect((await db.setPlans.get(slot(hold, 1, 2).id))!.goalTime).toBe(0);
  await clearGoalOverride(slot(hold, 1).id);
  expect((await db.setPlans.get(slot(hold, 1, 2).id))!.goalTime).toBe(45);
  await setGoalOverride(slot(hold, 1).id, { time: 30.5 }, 'future');
  await logSet(slot(hold, 1).id, actualsFor(ex, { ...values, time: 0 }));
  await logSet(slot(reps, 1).id, { reps: 8 });
  await logSet(slot(hold, 2).id, {}, false);
  vi.advanceTimersByTime(10);
  const final = slot(hold, 3);
  await logSet(final.id, { ...actualsFor(ex, { ...values, time: 61.25 }), type: plannedType(ex, final, seed.setPlans) });
  await logSet(slot(row, 1).id, { weight: 20, reps: 12 });
  const history = historyFor(buildHistories(await loadStatsInput()), 'Hold', 'time')!;
  expect(quickFills(history, 'kg')).toEqual([{ label: 'last 61.25s', time: 61.25 }]);
  const reference = mixedProgram(await exportProgram(program));
  if (seedOnly) return;
  for (const name of ['timed-native', 'timed-import']) {
    const phone = parseExport(fromPhone(name));
    expect(mixedProgram(phone)).toStrictEqual(reference);
    expect(mixedProgram(await exportProgram(await importProgram(phone)))).toStrictEqual(reference);
  }
});
