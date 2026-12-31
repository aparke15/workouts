import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Exercise, SetPlan } from '../domain/types';
import { db } from './db';
import { loadProgram, type FullProgram } from './repo';
import { logSetWithOutcome } from './stats';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';

// Noon, so a few hours either way stays on the same calendar day.
const MON = new Date(2026, 0, 5, 12).getTime();
const DAY = 86400_000;
const at = (t: number) => vi.setSystemTime(t);

beforeEach(async () => {
  // Only the clock: fake-indexeddb needs real timers.
  vi.useFakeTimers({ toFake: ['Date'] });
  at(MON);
  await db.delete();
  await db.open();
});
afterEach(() => {
  vi.useRealTimers();
});

const program = async (name: string) => (await loadProgram(await createFromTemplate(TEST_TEMPLATE, name)))!;
const exercise = (p: FullProgram, name: string): Exercise => p.exercises.find((e) => e.name === name)!;
const sets = (p: FullProgram, ex: Exercise, week: number): SetPlan[] =>
  p.plans.filter((x) => x.exerciseId === ex.id && x.week === week).sort((a, b) => a.setNumber - b.setNumber);

describe('logSetWithOutcome', () => {
  it('saves the set', async () => {
    const p = await program('a');
    const squat = exercise(p, 'dumbbell back squat');
    const [s1] = sets(p, squat, 1);
    await logSetWithOutcome(s1!.id, { weight: 65, reps: 10 });
    const logs = (await loadProgram(p.program.id))!.logs.filter((l) => l.setPlanId === s1!.id);
    expect(logs).toMatchObject([{ actualWeight: 65, actualReps: 10, done: true, date: MON }]);
  });

  it("the first time isn't a record, and today's sets don't compete", async () => {
    const p = await program('a');
    const squat = exercise(p, 'dumbbell back squat');
    const [s1, s2, s3] = sets(p, squat, 1);
    expect((await logSetWithOutcome(s1!.id, { weight: 65, reps: 10 })).records).toEqual([]);
    at(MON + 1000);
    expect((await logSetWithOutcome(s2!.id, { weight: 100, reps: 10 })).records).toEqual([]);
    at(MON + 2000);
    expect((await logSetWithOutcome(s3!.id, { weight: 120, reps: 12 })).records).toEqual([]);
  });

  it('beats only earlier days, across days and programs', async () => {
    const p = await program('a');
    const squat = exercise(p, 'dumbbell back squat');
    for (const s of sets(p, squat, 1)) await logSetWithOutcome(s.id, { weight: 65, reps: 10 });

    // Two days later: Monday's best is the record to beat.
    at(MON + 2 * DAY);
    const p2 = (await loadProgram(p.program.id))!;
    const [w2a, w2b, w2c] = sets(p2, squat, 2);
    expect((await logSetWithOutcome(w2a!.id, { weight: 60, reps: 10 })).records).toEqual([]);
    expect((await logSetWithOutcome(w2b!.id, { weight: 70, reps: 10 })).records).toEqual(['heaviest', 'best1rm']);
    // Still compared with Monday, not with the 70 logged a moment ago.
    expect((await logSetWithOutcome(w2c!.id, { weight: 65, reps: 11 })).records).toEqual(['best1rm']);

    // A week later, in another program with the same exercise: Wednesday's 70 is now the record.
    at(MON + 9 * DAY);
    const b = await program('b');
    const squatB = exercise(b, squat.name);
    const [b1, b2] = sets(b, squatB, 1);
    expect((await logSetWithOutcome(b1!.id, { weight: 70, reps: 10 })).records).toEqual([]);
    expect((await logSetWithOutcome(b2!.id, { weight: 75, reps: 8 })).records).toEqual(['heaviest', 'best1rm']);
  });

  it("more reps of a jump isn't a record", async () => {
    const p = await program('a');
    const press = exercise(p, 'dumbbell back squat');
    const log = async (name: string, day: number, week: number, reps: number) => {
      at(MON + day * DAY);
      await db.exercises.update(press.id, { name, metric: 'reps_only' });
      return (await logSetWithOutcome(sets((await loadProgram(p.program.id))!, press, week)[0]!.id, { reps })).records;
    };
    await log('box jump', 0, 1, 3);
    expect(await log('box jump', 7, 2, 10)).toEqual([]);
    // The same sets under a name that isn't a jump.
    expect(await log('my move', 7, 3, 12)).toEqual(['mostReps']);
  });

  it("other exercises' history doesn't count", async () => {
    const p = await program('a');
    const press = exercise(p, 'overhead press');
    const squat = exercise(p, 'dumbbell back squat');
    await logSetWithOutcome(sets(p, press, 1)[0]!.id, { weight: 45, reps: 10 });
    at(MON + 2 * DAY);
    const p2 = (await loadProgram(p.program.id))!;
    expect((await logSetWithOutcome(sets(p2, squat, 2)[0]!.id, { weight: 200, reps: 10 })).records).toEqual([]);
    expect((await logSetWithOutcome(sets(p2, press, 2)[0]!.id, { weight: 50, reps: 10 })).records).toEqual(['heaviest', 'best1rm']);
  });

  it('editing a logged set or skipping one is never a record', async () => {
    const p = await program('a');
    const squat = exercise(p, 'dumbbell back squat');
    await logSetWithOutcome(sets(p, squat, 1)[0]!.id, { weight: 65, reps: 10 });
    at(MON + 2 * DAY);
    const [a, b] = sets((await loadProgram(p.program.id))!, squat, 2);
    await logSetWithOutcome(a!.id, { weight: 60, reps: 10 });
    expect((await logSetWithOutcome(a!.id, { weight: 90, reps: 10 })).records).toEqual([]);
    expect(await logSetWithOutcome(b!.id, {}, false)).toEqual({ records: [], goal: 'skipped' });
  });

  it('says how the set compared with its goal', async () => {
    const p = await program('a');
    const squat = exercise(p, 'dumbbell back squat');
    const [s1, s2, s3] = sets(p, squat, 1);
    const g = s1!.goalWeight!;
    const reps = s1!.goalReps!;
    expect((await logSetWithOutcome(s1!.id, { weight: g, reps })).goal).toBe('at');
    expect((await logSetWithOutcome(s2!.id, { weight: g, reps: reps + 1 })).goal).toBe('above');
    expect((await logSetWithOutcome(s3!.id, { weight: g, reps: reps - 1 })).goal).toBe('below');
  });

  describe('by set type', () => {
    /** Monday: 65 × 10 on every set of week 1. Then two days later, week 2's sets. */
    const twoDaysOn = async () => {
      const p = await program('a');
      const squat = exercise(p, 'dumbbell back squat');
      for (const s of sets(p, squat, 1)) await logSetWithOutcome(s.id, { weight: 65, reps: 10 });
      at(MON + 2 * DAY);
      return sets((await loadProgram(p.program.id))!, squat, 2);
    };

    it('a warm-up that beats the best is no record and no cheer', async () => {
      const [a] = await twoDaysOn();
      expect(await logSetWithOutcome(a!.id, { weight: 100, reps: 10, type: 'warmup' })).toEqual({ records: [], goal: 'skipped' });
    });

    it('a failure set that beats the best is a record, judged against its goal', async () => {
      const [a] = await twoDaysOn();
      expect(await logSetWithOutcome(a!.id, { weight: 100, reps: a!.goalReps!, type: 'failure' })).toEqual({ records: ['heaviest', 'best1rm'], goal: 'above' });
    });

    it('a drop set can be a record, but is never judged against its goal', async () => {
      const [a] = await twoDaysOn();
      expect(await logSetWithOutcome(a!.id, { weight: 100, reps: 10, type: 'drop' })).toEqual({ records: ['heaviest', 'best1rm'], goal: 'skipped' });
    });
  });
});
