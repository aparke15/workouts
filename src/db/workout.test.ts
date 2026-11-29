import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { db } from './db';
import { loadProgram, logSet, type FullProgram } from './repo';
import { BUILTIN_TEMPLATES, createFromTemplate } from './templates';
import { activeMs, completeIfDone, currentSession, discardWorkout, finishWorkout, pauseWorkout, resumeWorkout, startWorkout } from './workout';
import { effectiveGoal } from '../domain/goals';
import { plansFor } from '../domain/progress';

let pid = '';
let full: FullProgram;
const dayNamed = (name: string) => full.days.find((d) => d.name === name)!;

beforeEach(async () => {
  await db.delete();
  await db.open();
  pid = await createFromTemplate(BUILTIN_TEMPLATES[0]!, 'p');
  full = (await loadProgram(pid))!;
});

async function logAll(dayId: string) {
  for (const p of plansFor((await loadProgram(pid))!, dayId, 1)) await logSet(p.id, { weight: effectiveGoal(p).weight, reps: effectiveGoal(p).reps, time: effectiveGoal(p).time });
}

describe('workout session', () => {
  it('times the workout without its pauses and saves it when the last set is logged', async () => {
    const day = dayNamed('cardio a');
    await startWorkout(pid, day.id, 1, 1_000);
    await pauseWorkout(61_000);
    expect(activeMs((await currentSession())!, 500_000)).toBe(60_000);
    await resumeWorkout(121_000);
    await logAll(day.id);
    const w = await completeIfDone(181_000);
    expect(w).toMatchObject({ programId: pid, dayId: day.id, week: 1, startedAt: 1_000, endedAt: 181_000, activeMs: 120_000 });
    expect(await currentSession()).toBeUndefined();
    expect(await db.workouts.count()).toBe(1);
  });

  it("doesn't end while sets are still open; finishing skips them", async () => {
    const day = dayNamed('strength a');
    await startWorkout(pid, day.id, 1);
    const first = plansFor(full, day.id, 1)[0]!;
    await logSet(first.id, { weight: 65, reps: 12 });
    expect(await completeIfDone()).toBeUndefined();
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
});
