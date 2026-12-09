import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { bodyEntryOn, deleteBodyEntry, deleteTimer, getAccountSettings, listBodyEntries, listTimers, logBody, saveTimer, updateAccountSettings } from './account';
import { db } from './db';
import { DEFAULT_PLATES } from '../domain/plates';
import { createFromTemplate, kgIncrement } from './templates';
import { loadProgram } from './repo';
import { TEST_TEMPLATE } from './testFixtures';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('account settings', () => {
  it('fills in defaults and keeps what was changed', async () => {
    expect(await getAccountSettings()).toEqual({
      unit: 'lb',
      mark: { kind: 'color', color: 'accent' },
      workoutView: 'programs',
      theme: 'midnight',
      countdown: 5,
      customTheme: undefined,
      plates: DEFAULT_PLATES,
    });
    // "custom" with no colors set up falls back to the default.
    await updateAccountSettings({ theme: 'custom' });
    expect((await getAccountSettings()).theme).toBe('midnight');
    await updateAccountSettings({ unit: 'kg' });
    await updateAccountSettings({ mark: { kind: 'emoji', emoji: '💪' } });
    await updateAccountSettings({ countdown: 0 });
    expect(await getAccountSettings()).toMatchObject({ unit: 'kg', mark: { kind: 'emoji', emoji: '💪' }, countdown: 0 });
    expect(((await db.accountSettings.get('settings')) as { dirty?: 1 } | undefined)?.dirty).toBe(1); // goes up with the next sync
  });

  it('fills in plates per unit, and saving one unit keeps the other', async () => {
    await updateAccountSettings({ plates: { lb: { bar: 35, plates: [45, 25, 10] } } });
    expect((await getAccountSettings()).plates).toEqual({ lb: { bar: 35, plates: [45, 25, 10] }, kg: DEFAULT_PLATES.kg });
    await updateAccountSettings({ plates: { kg: { bar: 15, plates: [20, 10] } } });
    await updateAccountSettings({ unit: 'kg' });
    expect((await getAccountSettings()).plates).toEqual({ lb: { bar: 35, plates: [45, 25, 10] }, kg: { bar: 15, plates: [20, 10] } });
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

  it("reads a day's entry, the latest one logged, and nothing once it's deleted", async () => {
    expect(await bodyEntryOn('2026-12-01')).toBeUndefined();
    await logBody({ date: '2026-12-01', weight: 180, unit: 'lb' });
    await logBody({ date: '2026-12-01', weight: 181, bodyFat: 17, unit: 'lb' });
    const entry = (await bodyEntryOn('2026-12-01'))!;
    expect(entry).toMatchObject({ date: '2026-12-01', weight: 181, bodyFat: 17 });
    expect(await bodyEntryOn('2026-12-02')).toBeUndefined();
    await deleteBodyEntry(entry.id);
    expect(await bodyEntryOn('2026-12-01')).toBeUndefined();
  });
});

describe('saved timers', () => {
  it('saves, changes and deletes a timer, each change going up with the next sync', async () => {
    const timer = { blocks: [{ kind: 'work' as const, time: 40 }, { kind: 'rest' as const, time: 20 }], repeat: 3, restBetween: 60 };
    const id = await saveTimer('  finisher ', timer);
    expect((await listTimers()).map((t) => t.name)).toEqual(['finisher']);
    await saveTimer('finisher', { ...timer, repeat: 4 }, id);
    const [t] = await listTimers();
    expect(t).toMatchObject({ id, timer: { repeat: 4 } });
    expect(((await db.timers.get(id)) as { dirty?: 1 } | undefined)?.dirty).toBe(1);
    await deleteTimer(id);
    expect(await listTimers()).toEqual([]);
  });
});
