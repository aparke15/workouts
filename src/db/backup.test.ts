import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { buildBackup, parseBackup, planRestore, type Backup } from '../domain/backup';
import { RECORD_KINDS } from '../domain/kinds';
import type { Program, SetPlan } from '../domain/types';
import { SNOOZED_UNTIL, applyRestore, firstDataAt, localLookup, snoozeNudge, snoozedUntil } from './backup';
import { settingScope } from '../sync/spaceLifecycle';
import { db, withoutSyncMark } from './db';
import { clearGoalOverride, loadProgram, logSet, setGoalOverride } from './repo';
import { TEST_TEMPLATE } from './testFixtures';
import { createFromTemplate } from './templates';
import { undoable } from './undo';

/*
 * Restoring into this phone's database: what a merge writes, how it's marked for sync, and undo.
 */

beforeEach(async () => {
  await db.delete();
  await db.open();
});

/** A backup of everything on this phone now, as a file would carry it. */
async function fileNow(): Promise<Backup> {
  const rows: Record<string, unknown[]> = {};
  for (const k of RECORD_KINDS) rows[k] = (await db.recordTable(k).toArray()).map(withoutSyncMark);
  const b = buildBackup({ source: 'phone', at: Date.now(), spaces: [{ info: { id: null, name: 'this phone', role: 'trainer', personal: true }, rows: rows as never }], account: {} });
  return JSON.parse(JSON.stringify(b)) as Backup;
}

async function restore(file: Backup) {
  const { backup } = parseBackup(file, Date.now());
  const plan = planRestore(await localLookup(), backup.spaces[0], backup.account);
  return { plan, ...(await undoable(() => applyRestore(plan))) };
}

describe('restoring a backup on this phone', () => {
  it('brings back a wiped phone, marked to sync with the rows’ own times, goals worked out', async () => {
    const id = await createFromTemplate(TEST_TEMPLATE, 'my block');
    const program = (await db.programs.get(id))!;
    const plans = await db.setPlans.where('programId').equals(id).toArray();
    const file = await fileNow();
    await db.delete();
    await db.open();

    const { plan, value } = await restore(file);
    expect(value).toBe(plan.put.length);
    expect([...plan.programs]).toContain(id);
    const back = (await db.programs.get(id))!;
    expect(back).toMatchObject({ name: 'my block', updatedAt: program.updatedAt, dirty: 1 });
    expect((await loadProgram(id))?.program.name).toBe('my block');
    // Goals worked out again: still one plan per set, the same ids.
    expect((await db.setPlans.where('programId').equals(id).toArray()).map((p: SetPlan) => p.id).sort()).toEqual(plans.map((p) => p.id).sort());
  });

  it('keeps edits made after the backup, and undoes as fresh edits', async () => {
    const id = await createFromTemplate(TEST_TEMPLATE, 'my block');
    const file = await fileNow();
    // Renamed after the backup: newer here, kept.
    await db.programs.update(id, { name: 'renamed', updatedAt: Date.now() + 10 });
    // Deleted after the backup...
    const day = (await db.days.where('programId').equals(id).first())!;
    await db.days.update(day.id, { deletedAt: Date.now() + 10, updatedAt: Date.now() + 10 });
    // ...and a day that's only in the file, older edit here.
    const other = (await db.days.where('programId').equals(id).toArray())[1]!;
    const filed = file.spaces[0]!.records.days!.find((d) => d.id === other.id)!;
    filed.updatedAt = Date.now() + 20;
    (filed as { name?: string }).name = 'from the file';

    const { plan, undo } = await restore(file);
    expect(plan.put.map((p) => p.row.id)).toEqual([other.id]);
    expect((await db.programs.get(id))?.name).toBe('renamed');
    expect((await db.days.get(day.id))?.deletedAt).toBeDefined();
    expect((await db.days.get(other.id))?.name).toBe('from the file');

    const before = Date.now();
    await undo();
    const reverted = (await db.days.get(other.id))!;
    expect(reverted.name).toBe(other.name);
    expect(reverted.updatedAt).toBeGreaterThanOrEqual(before);
    expect(reverted).toMatchObject({ dirty: 1 });
  });

  it('keeps the goals set by hand last, whichever rows are newer', async () => {
    const id = await createFromTemplate(TEST_TEMPLATE, 'my block');
    const plans = (await db.setPlans.where('programId').equals(id).toArray()).filter((p) => p.week === 3 && p.setNumber === 1);
    const [kept, brought, cleared] = plans.map((p) => p.id) as [string, string, string];
    await setGoalOverride(brought, { weight: 70, reps: 5 }, 'week');
    await setGoalOverride(cleared, { weight: 70, reps: 5 }, 'week');
    const file = await fileNow();
    const filed = (planId: string) => file.spaces[0]!.records.setPlans!.find((p) => p.id === planId)! as SetPlan;
    // Since the backup: one goal set, one cleared. Then the goals were worked out again on the phone the file is from.
    await setGoalOverride(kept, { weight: 80, reps: 5 }, 'week');
    await clearGoalOverride(cleared);
    for (const planId of [kept, cleared]) filed(planId).updatedAt = Date.now() + 1000;
    // And a goal here that never had a time, in a newer row, as an app from before goal times leaves it.
    await db.setPlans.update(brought, { override: undefined, overrideAt: undefined, updatedAt: Date.now() + 1000 });

    const { undo } = await restore(file);
    const goals = async () => (await db.setPlans.bulkGet([kept, brought, cleared])).map((p) => p?.override?.weight);
    expect(await goals()).toEqual([80, 70, undefined]);
    await logSet((await db.setPlans.where('programId').equals(id).first())!.id, { weight: 45, reps: 5 });
    expect(await goals()).toEqual([80, 70, undefined]);
    expect((await restore(file)).plan.put).toEqual([]);
    await undo();
    expect(await goals()).toEqual([80, undefined, undefined]);
  });

  it('a second restore of the same file writes nothing', async () => {
    await createFromTemplate(TEST_TEMPLATE, 'my block');
    const file = await fileNow();
    const { plan } = await restore(file);
    expect(plan.put).toEqual([]);
    expect(plan.space.same).toBeGreaterThan(0);
    expect((await db.programs.toArray()).map((p: Program) => p.name)).toEqual(['my block']);
  });
});

describe('the backup nudge on this phone', () => {
  it("dates the phone's data from its oldest live program, weigh-in or timer", async () => {
    expect(await firstDataAt()).toBeUndefined();
    await db.programs.add({ id: 'gone', name: 'x', weeks: 1, notes: '', isTemplate: false, createdAt: 5, updatedAt: 9, deletedAt: 9 });
    await db.bodyEntries.add({ id: 'w-2026-11-02', date: '2026-11-02', weight: 180, unit: 'lb', createdAt: 20, updatedAt: 20 });
    await db.timers.add({ id: 't', name: 'tabata', timer: { blocks: [{ kind: 'work', time: 20 }], repeat: 8, restBetween: 0 }, createdAt: 10, updatedAt: 10 } as never);
    expect(await firstDataAt()).toBe(10);
  });

  it('keeps the snooze on this phone', async () => {
    await snoozeNudge(123);
    expect(await snoozedUntil()).toBe(123);
    expect(settingScope(SNOOZED_UNTIL)).toBe('phone');
  });
});
