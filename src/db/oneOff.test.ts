import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { db } from './db';
import { pastOneOffs, startOneOff } from './oneOff';
import { addExercise, changeSetCount, listPrograms, loadProgram, logSet, setSupersetWithNext } from './repo';
import { loadStatsInput } from './stats';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';
import { currentSession, discardWorkout, finishWorkout } from './workout';
import { trainingByDay, dayKey } from '../domain/calendar';
import { ONE_OFFS_ID } from '../domain/oneOff';
import { plansFor } from '../domain/progress';
import { buildHistories } from '../domain/stats';
import type { ExerciseInput } from './repo';

const lift = (name: string, sets = 3): ExerciseInput => ({
  name,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: sets,
  startWeight: 50,
  progression: { type: 'none', increment: 0, unit: 'lb' },
  restSeconds: 90,
});

const oneOffs = async () => (await loadProgram(ONE_OFFS_ID))!;

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('one-off workouts', () => {
  it('logs a workout of exercises picked on the day, outside any program, and marks the calendar', async () => {
    const dayId = await startOneOff({ name: 'hotel gym' }, 1_000);
    expect(await currentSession()).toMatchObject({ programId: ONE_OFFS_ID, dayId, week: 1, startedAt: 1_000 });
    const ex = await addExercise(dayId, lift('goblet squat'), { from: 1 });
    const [first] = plansFor(await oneOffs(), dayId, 1);
    await logSet(first!.id, { weight: 40, reps: 10 });
    const w = await finishWorkout(61_000);
    expect(w).toMatchObject({ programId: ONE_OFFS_ID, dayId, activeMs: 60_000 });

    // Logged like any workout: the open sets are skipped, it marks its day, and it counts toward the exercise's history.
    const full = await oneOffs();
    expect(full.logs.filter((l) => l.exerciseId === ex).map((l) => l.done).sort()).toEqual([false, false, true]);
    const [workouts, days, programs, exercises, logs] = await Promise.all([db.workouts.toArray(), db.days.toArray(), db.programs.toArray(), db.exercises.toArray(), db.setLogs.toArray()]);
    expect(trainingByDay({ workouts, days, programs, exercises, logs }).get(dayKey(61_000))).toEqual([expect.objectContaining({ dayName: 'hotel gym', oneOff: true, workoutId: w!.id })]);
    expect([...buildHistories(await loadStatsInput()).values()].map((h) => h.name)).toEqual(['goblet squat']);
  });

  it('keeps its program out of program lists, alongside a real one', async () => {
    const pid = await createFromTemplate(TEST_TEMPLATE, 'p');
    await startOneOff({ name: 'extra' });
    expect((await listPrograms()).map((e) => e.program.id)).toEqual([pid]);
    // A second one-off adds a day to the same hidden program.
    await finishWorkout();
    await startOneOff({ name: '' });
    expect((await oneOffs()).days.sort((a, b) => a.order - b.order).map((d) => d.name)).toEqual(['extra', 'workout']);
    expect(await db.programs.count()).toBe(2);
  });

  it('starts one like an earlier one: its exercises, set counts and supersets, aiming at the weight done', async () => {
    const first = await startOneOff({ name: 'arms' }, 1_000);
    const curl = await addExercise(first, lift('curl'), { from: 1 });
    const press = await addExercise(first, lift('press'), { from: 1 });
    await addExercise(first, lift('dips', 2), { from: 1 });
    await changeSetCount(curl, 1, 1, 'week');
    await setSupersetWithNext(curl, true);
    for (const p of plansFor(await oneOffs(), first, 1).filter((p) => p.exerciseId === curl)) await logSet(p.id, { weight: 30, reps: 10 });
    const last = plansFor(await oneOffs(), first, 1).find((p) => p.exerciseId === press)!;
    await logSet(last.id, { weight: 95, reps: 8 });
    await finishWorkout(2_000);

    expect(await pastOneOffs()).toEqual([{ dayId: first, name: 'arms', at: 2_000, exercises: ['curl', 'press', 'dips'] }]);
    const again = await startOneOff({ name: 'arms again', from: first }, 3_000);
    const full = await oneOffs();
    const copies = full.exercises.filter((e) => e.dayId === again).sort((a, b) => a.order - b.order);
    expect(copies.map((e) => [e.name, e.startWeight, plansFor(full, again, 1).filter((p) => p.exerciseId === e.id).length])).toEqual([
      ['curl', 30, 4],
      ['press', 95, 3],
      ['dips', 50, 2],
    ]);
    // The superset comes along, as its own.
    const [c, p, d] = copies;
    expect(c!.supersetId).toBeDefined();
    expect(c!.supersetId).toBe(p!.supersetId);
    expect(c!.supersetId).not.toBe(full.exercises.find((e) => e.id === curl)!.supersetId);
    expect(d!.supersetId).toBeUndefined();
    // Nothing of it is logged yet.
    expect(full.logs.filter((l) => copies.some((e) => e.id === l.exerciseId))).toEqual([]);
  });

  it('discarding one takes away its day, exercises and sets, and saves no workout', async () => {
    const dayId = await startOneOff({ name: 'oops' });
    await addExercise(dayId, lift('row'), { from: 1 });
    await logSet(plansFor(await oneOffs(), dayId, 1)[0]!.id, { weight: 60, reps: 10 });
    await discardWorkout();
    expect(await currentSession()).toBeUndefined();
    const full = await oneOffs();
    expect(full.days).toEqual([]);
    expect(full.exercises).toEqual([]);
    expect(full.logs).toEqual([]);
    expect(await db.workouts.count()).toBe(0);
    expect(await pastOneOffs()).toEqual([]);
  });
});
