import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { trainingByDay } from '../domain/calendar';
import { summarizeClient } from '../domain/clients';
import { buildHistories, weeklySummary } from '../domain/stats';
import { db } from './db';
import { createProgram, deleteProgram, loadProgram, logSet, programHasTraining } from './repo';
import { loadStatsInput } from './stats';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';
import { undoable } from './undo';
import { finishWorkout, startWorkout } from './workout';

// Noon, so a few hours either way stays on the same calendar day.
const MON = new Date(2026, 0, 5, 12).getTime();

beforeEach(async () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(MON);
  await db.delete();
  await db.open();
});
afterEach(() => {
  vi.useRealTimers();
});

/** What the calendar, a trainer's client overview and progress each show, read from this phone's records. */
async function everywhere() {
  const [workouts, days, programs, exercises, logs, states] = await Promise.all([
    db.workouts.toArray(),
    db.days.toArray(),
    db.programs.toArray(),
    db.exercises.toArray(),
    db.setLogs.toArray(),
    db.programStates.toArray(),
  ]);
  const stats = await loadStatsInput();
  return {
    calendar: [...trainingByDay({ workouts, days, programs, exercises, logs }).values()].flat().length,
    overview: summarizeClient({ workouts, days, programs, exercises, logs, states }, MON + 3600_000).lastTrained,
    histories: buildHistories(stats).size,
    week: weeklySummary(stats, 1, MON)[0],
  };
}

describe("a deleted program's training", () => {
  it('is left out of the calendar, client overview and progress, and comes back when the program is restored', async () => {
    const id = await createFromTemplate(TEST_TEMPLATE, 'gone');
    const p = (await loadProgram(id))!;
    const squat = p.exercises.find((e) => e.name === 'dumbbell back squat')!;
    const plan = p.plans.find((x) => x.exerciseId === squat.id && x.week === 1)!;
    await startWorkout(id, squat.dayId, 1);
    await logSet(plan.id, { weight: 65, reps: 10 });
    vi.setSystemTime(MON + 1800_000);
    await finishWorkout();

    const shown = await everywhere();
    expect(shown).toMatchObject({ calendar: 1, histories: 1, week: { workouts: 1, sets: 1 } });
    expect(shown.overview).toBeDefined();
    expect(await programHasTraining(id)).toBe(true);

    const { undo } = await undoable(() => deleteProgram(id));
    expect(await everywhere()).toMatchObject({ calendar: 0, overview: undefined, histories: 0, week: { workouts: 0, sets: 0 } });
    // The training itself isn't deleted.
    expect((await db.workouts.toArray()).every((w) => w.deletedAt === undefined)).toBe(true);
    expect((await db.setLogs.toArray()).every((l) => l.deletedAt === undefined)).toBe(true);

    await undo();
    expect(await everywhere()).toEqual(shown);
  });

  it('a program with no training has none to lose', async () => {
    const id = await createProgram({ name: 'empty', weeks: 4, isTemplate: false });
    expect(await programHasTraining(id)).toBe(false);
  });
});
