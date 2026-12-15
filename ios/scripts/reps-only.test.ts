import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { exportProgram, importProgram, parseExport, type ProgramExport } from '../../src/db/io';
import { addDay, addExercise, clearGoalOverride, createProgram, logSet, setGoalOverride } from '../../src/db/repo';
import { actualsFor, goalValues } from '../../src/domain/goals';
import { defaultRange } from '../../src/domain/library';
import { buildHistories } from '../../src/domain/stats';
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
