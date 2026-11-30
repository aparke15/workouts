import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { ACTIVE_PROGRAM, db, setSetting } from './db';
import { dropLegacySample } from './legacy';
import { loadProgram, logSet, setActiveProgram } from './repo';
import { TEST_TEMPLATE } from './testFixtures';
import { createFromTemplate } from './templates';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('dropLegacySample', () => {
  it('removes the untouched sample from a device seeded by an old build', async () => {
    const sample = await createFromTemplate(TEST_TEMPLATE, 'current program');
    const mine = await createFromTemplate(TEST_TEMPLATE, 'my block');
    await setActiveProgram(sample);
    await setSetting('seeded', '1');
    expect(await dropLegacySample(db)).toBe(1);
    expect((await db.programs.toArray()).map((p) => p.id)).toEqual([mine]);
    expect(await db.days.where('programId').equals(sample).count()).toBe(0);
    expect(await db.settings.get(ACTIVE_PROGRAM)).toBeUndefined();
    expect(await db.settings.get('seeded')).toBeUndefined();
  });

  it('keeps a sample that has logged sets, and does nothing on devices that were never seeded', async () => {
    const used = await createFromTemplate(TEST_TEMPLATE, 'current program');
    await logSet((await loadProgram(used))!.plans[0]!.id, { weight: 50, reps: 10 });
    expect(await dropLegacySample(db)).toBe(0);
    await setSetting('seeded', '1');
    expect(await dropLegacySample(db)).toBe(0);
    expect(await db.programs.count()).toBe(1);
  });
});
