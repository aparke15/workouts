import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { getAccountSettings, listBodyEntries, logBody, updateAccountSettings } from './account';
import { db } from './db';
import { createFromTemplate, kgIncrement } from './templates';
import { loadProgram } from './repo';
import { TEST_TEMPLATE } from './testFixtures';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('account settings', () => {
  it('fills in defaults and keeps what was changed', async () => {
    expect(await getAccountSettings()).toEqual({ unit: 'lb', mark: { kind: 'color', color: 'green' }, workoutView: 'programs', theme: 'midnight', customTheme: undefined });
    // "custom" with no colors set up falls back to the default.
    await updateAccountSettings({ theme: 'custom' });
    expect((await getAccountSettings()).theme).toBe('midnight');
    await updateAccountSettings({ unit: 'kg' });
    await updateAccountSettings({ mark: { kind: 'emoji', emoji: '💪' } });
    expect(await getAccountSettings()).toMatchObject({ unit: 'kg', mark: { kind: 'emoji', emoji: '💪' } });
    expect(((await db.accountSettings.get('settings')) as { dirty?: 1 } | undefined)?.dirty).toBe(1); // goes up with the next sync
  });

  it('builds a template in kilograms when that is the default', async () => {
    expect([5, 10, 2.5, 0].map(kgIncrement)).toEqual([2.5, 5, 1.25, 0]);
    const p = (await loadProgram(await createFromTemplate(TEST_TEMPLATE, 'kg block', { unit: 'kg' })))!;
    const weighted = p.exercises.filter((e) => e.progression.increment > 0);
    expect(weighted.length).toBeGreaterThan(0);
    expect(weighted.every((e) => e.progression.unit === 'kg' && e.progression.increment === 2.5)).toBe(true);
  });
});

describe('weigh-ins', () => {
  it('keeps one per day: a second replaces the first, and an empty one removes it', async () => {
    await logBody({ date: '2026-12-01', weight: 180, unit: 'lb' });
    await logBody({ date: '2026-12-02', weight: 179, bodyFat: 18, unit: 'lb' });
    await logBody({ date: '2026-12-01', weight: 181, unit: 'lb' });
    expect((await listBodyEntries()).map((e) => [e.date, e.weight])).toEqual([
      ['2026-12-01', 181],
      ['2026-12-02', 179],
    ]);
    await logBody({ date: '2026-12-02', unit: 'lb' });
    expect((await listBodyEntries()).map((e) => e.date)).toEqual(['2026-12-01']);
  });
});
