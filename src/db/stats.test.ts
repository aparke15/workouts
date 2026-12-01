import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { db } from './db';
import { loadProgram, logSet } from './repo';
import { recordChecker } from './stats';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';

const DAY = 86400_000;

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('recordChecker', () => {
  it('compares a new set with earlier days only, across programs', async () => {
    const a = (await loadProgram(await createFromTemplate(TEST_TEMPLATE, 'a')))!;
    const squat = a.exercises.find((e) => e.metric === 'weight_reps')!;
    const [p1] = a.plans.filter((p) => p.exerciseId === squat.id && p.week === 1);
    await logSet(p1!.id, { weight: 100, reps: 8 });

    // Same day: nothing to beat yet.
    expect((await recordChecker(squat))({ weight: 200, reps: 8 })).toEqual([]);

    // Move that set to last week; now it's the record, and a new program's squat is compared with it.
    await db.setLogs.toCollection().modify({ date: Date.now() - 7 * DAY });
    const b = (await loadProgram(await createFromTemplate(TEST_TEMPLATE, 'b')))!;
    const squatB = b.exercises.find((e) => e.name === squat.name)!;
    const check = await recordChecker(squatB);
    expect(check({ weight: 105, reps: 8 })).toEqual(['heaviest', 'best1rm']);
    expect(check({ weight: 100, reps: 9 })).toEqual(['best1rm']);
    expect(check({ weight: 95, reps: 8 })).toEqual([]);
  });
});
