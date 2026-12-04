import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { trainingByDay } from '../domain/calendar';
import { db } from './db';
import { createProgram, deleteProgram, listPrograms, listRecentlyDeleted, loadProgram, logSet, restoreProgram, setActiveProgram } from './repo';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';

const DAY = 24 * 3600_000;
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

/** A program made from the test template with one done set logged in it. */
async function trained(name: string): Promise<string> {
  const id = await createFromTemplate(TEST_TEMPLATE, name);
  const p = (await loadProgram(id))!;
  await logSet(p.plans[0]!.id, { weight: 65, reps: 10 });
  return id;
}

async function calendarEntries() {
  const [workouts, days, programs, exercises, logs] = await Promise.all([db.workouts.toArray(), db.days.toArray(), db.programs.toArray(), db.exercises.toArray(), db.setLogs.toArray()]);
  return [...trainingByDay({ workouts, days, programs, exercises, logs }).values()].flat().length;
}

const names = async (at?: number) => (await listRecentlyDeleted(at)).map((p) => p.name);

describe('recently deleted programs', () => {
  it('lists programs with training deleted in the last 30 days, most recently deleted first', async () => {
    const a = await trained('a');
    const b = await trained('b');
    await deleteProgram(a);
    vi.setSystemTime(MON + DAY);
    await deleteProgram(b);
    expect(await names()).toEqual(['b', 'a']);
  });

  it('stops listing a program 30 days after it was deleted, without erasing it', async () => {
    const id = await trained('old');
    await deleteProgram(id);
    expect(await names(MON + 30 * DAY - 1)).toEqual(['old']);
    expect(await names(MON + 30 * DAY)).toEqual([]);
    expect(await db.programs.get(id)).toBeDefined();
  });

  it("leaves out programs that never had training, drafts and templates, and live ones", async () => {
    const empty = await createProgram({ name: 'empty', weeks: 4, isTemplate: false });
    const draft = await createProgram({ name: 'draft', weeks: 4, isTemplate: false, draft: true });
    const template = await createProgram({ name: 'template', weeks: 4, isTemplate: true });
    await trained('live');
    for (const id of [empty, draft, template]) await deleteProgram(id);
    expect(await names()).toEqual([]);
  });
});

describe('restoreProgram', () => {
  it('brings a deleted program back with its training, and it leaves recently deleted', async () => {
    const id = await trained('back');
    await setActiveProgram(id);
    const before = await loadProgram(id);
    expect(await calendarEntries()).toBe(1);

    await deleteProgram(id);
    expect(await loadProgram(id)).toBeUndefined();
    expect(await calendarEntries()).toBe(0);

    vi.setSystemTime(MON + DAY);
    await restoreProgram(id);
    const after = (await loadProgram(id))!;
    expect(after.program.deletedAt).toBeUndefined();
    expect(after.program.updatedAt).toBe(MON + DAY);
    expect(after.logs).toEqual(before!.logs);
    expect(after.days).toEqual(before!.days);
    expect(await calendarEntries()).toBe(1);
    expect(await names()).toEqual([]);
    expect((await listPrograms()).find((e) => e.program.id === id)?.status).toBe('active');
  });

  it('keeps its name when a live program has the same one', async () => {
    const gone = await trained('same');
    await deleteProgram(gone);
    const live = await trained('same');
    await restoreProgram(gone);
    const listed = (await listPrograms()).filter((e) => e.program.name === 'same').map((e) => e.program.id);
    expect(listed.sort()).toEqual([gone, live].sort());
  });

  it('does nothing to a program that is not deleted', async () => {
    const id = await trained('here');
    const before = await db.programs.get(id);
    vi.setSystemTime(MON + DAY);
    await restoreProgram(id);
    expect(await db.programs.get(id)).toEqual(before);
  });
});
