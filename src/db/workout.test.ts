import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { db } from './db';
import { addExercise, changeSetCount, finishDay, loadProgram, logSet, unskipDay, updateExercise, type FullProgram } from './repo';
import { TEST_TEMPLATE } from './testFixtures';
import { createFromTemplate } from './templates';
import { activeMs, currentSession, deleteWorkout, discardWorkout, finishedWorkout, finishWorkout, pauseWorkout, resumeWorkout, startWorkout, updateWorkoutTimes } from './workout';
import { effectiveGoal } from '../domain/goals';
import { dayHasWork, isDaySkipped, plansFor } from '../domain/progress';
import { startOneOff } from './oneOff';

let pid = '';
let full: FullProgram;
const dayNamed = (name: string) => full.days.find((d) => d.name === name)!;

beforeEach(async () => {
  await db.delete();
  await db.open();
  pid = await createFromTemplate(TEST_TEMPLATE, 'p');
  full = (await loadProgram(pid))!;
});

async function logAll(dayId: string) {
  for (const p of plansFor((await loadProgram(pid))!, dayId, 1)) await logSet(p.id, { weight: effectiveGoal(p).weight, reps: effectiveGoal(p).reps, time: effectiveGoal(p).time });
}

describe('skipping a workout', () => {
  it('moves the program to the next week once every day is done or skipped, without a finished workout', async () => {
    for (const d of full.days.filter((x) => dayHasWork(full, x.id, 1))) {
      expect((await loadProgram(pid))!.currentWeek).toBe(1);
      await finishDay(pid, d.id, 1);
    }
    const after = (await loadProgram(pid))!;
    expect(after.currentWeek).toBe(2);
    expect(isDaySkipped(after, dayNamed('strength a').id, 1)).toBe(true);
    expect(await db.workouts.count()).toBe(0);
  });

  it('unskipping opens the skipped sets again and keeps the ones that were done', async () => {
    const day = dayNamed('strength a');
    const other = dayNamed('cardio a');
    const first = plansFor(full, day.id, 1)[0]!;
    await logSet(first.id, { weight: 65, reps: 12 });
    await finishDay(pid, day.id, 1);
    await finishDay(pid, other.id, 1);
    await unskipDay(pid, day.id, 1);
    const after = (await loadProgram(pid))!;
    const ids = new Set(plansFor(after, day.id, 1).map((p) => p.id));
    expect(after.logs.filter((l) => ids.has(l.setPlanId)).map((l) => l.setPlanId)).toEqual([first.id]);
    expect(isDaySkipped(after, other.id, 1)).toBe(true);
    expect(after.currentWeek).toBe(1);
  });

  it('unskipping brings its goals in line with changes made while it was skipped', async () => {
    const day = dayNamed('strength a');
    // IndexedDB key order can put the timed plank first. Exercise a rep goal.
    const ex = full.exercises.find((e) => e.dayId === day.id && e.name === 'dumbbell back squat')!;
    const first = plansFor(full, day.id, 1).find((p) => p.exerciseId === ex.id)!;
    const reps = async () => (await loadProgram(pid))!.plans.find((p) => p.id === first.id)!.goalReps;
    await finishDay(pid, day.id, 1);
    await updateExercise(ex.id, { ...ex, repRange: '5' });
    expect(await reps()).toBe(first.goalReps);
    await unskipDay(pid, day.id, 1);
    expect(await reps()).toBe(5);
  });

  it('unskipping clears the skips of both phones that skipped it', async () => {
    const day = dayNamed('strength a');
    await finishDay(pid, day.id, 1);
    for (const l of await db.setLogs.toArray()) await db.setLogs.add({ ...l, id: `other-${l.id}`, updatedAt: l.updatedAt - 1 });
    await unskipDay(pid, day.id, 1);
    expect((await loadProgram(pid))!.logs).toEqual([]);
  });

  it("can't be unskipped once a later week has logs, so finished weeks stay finished", async () => {
    const day = dayNamed('strength a');
    await finishDay(pid, day.id, 1);
    await logSet(plansFor(full, day.id, 2)[0]!.id, { weight: 65, reps: 12 });
    await expect(unskipDay(pid, day.id, 1)).rejects.toThrow('later week');
    expect(isDaySkipped((await loadProgram(pid))!, day.id, 1)).toBe(true);
  });
});

describe('workout session', () => {
  it('times the workout without its pauses and keeps it open after the last set until it is ended', async () => {
    const day = dayNamed('cardio a');
    await startWorkout(pid, day.id, 1, 1_000);
    await pauseWorkout(61_000);
    expect(activeMs((await currentSession())!, 500_000)).toBe(60_000);
    await resumeWorkout(121_000);
    await logAll(day.id);
    expect(await currentSession()).toBeDefined();
    const w = await finishWorkout(181_000);
    expect(w).toMatchObject({ programId: pid, dayId: day.id, week: 1, startedAt: 1_000, endedAt: 181_000, activeMs: 120_000 });
    expect(await currentSession()).toBeUndefined();
    expect(await db.workouts.count()).toBe(1);
  });

  it('ending early skips the open sets', async () => {
    const day = dayNamed('strength a');
    await startWorkout(pid, day.id, 1);
    const first = plansFor(full, day.id, 1)[0]!;
    await logSet(first.id, { weight: 65, reps: 12 });
    expect(await finishWorkout()).toBeDefined();
    const after = (await loadProgram(pid))!;
    const logs = after.logs.filter((l) => l.week === 1);
    expect(logs.filter((l) => l.done)).toHaveLength(1);
    expect(logs.filter((l) => !l.done)).toHaveLength(plansFor(after, day.id, 1).length - 1);
  });

  it('discarding clears only the sets logged during it and saves no workout', async () => {
    const day = dayNamed('strength a');
    const [a, b] = plansFor(full, day.id, 1);
    await logSet(a!.id, { weight: 65, reps: 12 });
    await new Promise((r) => setTimeout(r, 5));
    await startWorkout(pid, day.id, 1);
    await logSet(b!.id, { weight: 65, reps: 12 });
    await discardWorkout();
    const after = (await loadProgram(pid))!;
    expect(after.logs.map((l) => l.setPlanId)).toEqual([a!.id]);
    expect(await currentSession()).toBeUndefined();
    expect(await db.workouts.count()).toBe(0);
  });

  it('adds a set or a one-off exercise mid-workout; discarding drops the one-off', async () => {
    const day = dayNamed('strength a');
    await startWorkout(pid, day.id, 2);
    const squat = full.exercises.find((e) => e.dayId === day.id)!;
    const before = plansFor(full, day.id, 2).filter((p) => p.exerciseId === squat.id).length;
    await changeSetCount(squat.id, 2, 1, 'week');
    const exId = await addExercise(day.id, { name: 'curl', metric: 'weight_reps', repRange: '10', defaultSets: 2, progression: { type: 'none', increment: 0, unit: 'lb' }, restSeconds: 60 }, { from: 2, until: 2 });
    let after = (await loadProgram(pid))!;
    expect(plansFor(after, day.id, 2).filter((p) => p.exerciseId === squat.id)).toHaveLength(before + 1);
    expect(plansFor(after, day.id, 3).filter((p) => p.exerciseId === squat.id)).toHaveLength(before);
    expect(after.plans.filter((p) => p.exerciseId === exId).map((p) => p.week)).toEqual([2, 2]);
    await discardWorkout();
    after = (await loadProgram(pid))!;
    expect(after.exercises.some((e) => e.id === exId)).toBe(false);
  });
});

describe('editing a finished workout', () => {
  const HOUR = 3600_000;
  // Started at 6pm, ended by accident the next morning at 8am.
  const forgot = async () => {
    const day = dayNamed('strength a');
    await startWorkout(pid, day.id, 1, 18 * HOUR);
    return (await finishWorkout(32 * HOUR))!;
  };

  it('fixes an end pressed the next day: its time becomes the new span', async () => {
    const w = await forgot();
    expect(w.activeMs).toBe(14 * HOUR);
    const fixed = await updateWorkoutTimes(w.id, { endedAt: 19 * HOUR }, 40 * HOUR);
    expect(fixed).toMatchObject({ startedAt: 18 * HOUR, endedAt: 19 * HOUR, activeMs: HOUR, updatedAt: 40 * HOUR });
    expect(await db.workouts.get(w.id)).toMatchObject({ endedAt: 19 * HOUR, activeMs: HOUR });
    // Or the time on its own (say a long pause).
    await updateWorkoutTimes(w.id, { activeMs: 45 * 60_000 }, 41 * HOUR);
    expect(await db.workouts.get(w.id)).toMatchObject({ startedAt: 18 * HOUR, endedAt: 19 * HOUR, activeMs: 45 * 60_000 });
  });

  it('refuses times that make no sense, saving nothing', async () => {
    const w = await forgot();
    await expect(updateWorkoutTimes(w.id, { endedAt: 17 * HOUR }, 40 * HOUR)).rejects.toThrow(/end after it starts/);
    await expect(updateWorkoutTimes(w.id, { endedAt: 50 * HOUR }, 40 * HOUR)).rejects.toThrow(/future/);
    await expect(updateWorkoutTimes(w.id, { activeMs: 20 * HOUR }, 40 * HOUR)).rejects.toThrow(/longer than/);
    expect(await db.workouts.get(w.id)).toEqual(w);
  });

  it('deletes one: it leaves the calendar, its sets stay', async () => {
    const day = dayNamed('strength a');
    await startWorkout(pid, day.id, 1);
    await logSet(plansFor(full, day.id, 1)[0]!.id, { weight: 65, reps: 12 });
    const w = (await finishWorkout())!;
    await deleteWorkout(w.id);
    expect((await db.workouts.get(w.id))!.deletedAt).toBeDefined();
    expect((await loadProgram(pid))!.logs.filter((l) => l.done)).toHaveLength(1);
    await expect(updateWorkoutTimes(w.id, { activeMs: 1 })).rejects.toThrow(/gone/);
  });
});

describe('finished workout', () => {
  it("reads a workout with its day's and program's names, and nothing once it's missing or deleted", async () => {
    expect(await finishedWorkout('nope')).toBeNull();
    const day = dayNamed('strength a');
    await startWorkout(pid, day.id, 1);
    const w = (await finishWorkout())!;
    expect(await finishedWorkout(w.id)).toEqual({ workout: w, dayName: 'strength a', programName: 'p', isOneOff: false });
    await deleteWorkout(w.id);
    expect(await finishedWorkout(w.id)).toBeNull();
  });

  it('marks a one-off as one', async () => {
    await startOneOff({ name: 'hotel gym' });
    const w = (await finishWorkout())!;
    expect(await finishedWorkout(w.id)).toMatchObject({ dayName: 'hotel gym', isOneOff: true });
  });
});
