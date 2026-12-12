import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, expect, it, vi } from 'vitest';
import { LiftDB, SpaceLoadingError, TABLES, db, type RecordKind } from '../db/db';
import { applyRestore, localLookup } from '../db/backup';
import { exportProgram } from '../db/io';
import { changeSetCount, copyProgram, listPrograms, loadProgram, logSet, mustLoad, setGoalOverride, regenerate } from '../db/repo';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { createFromTemplate } from '../db/templates';
import { planRestore } from '../domain/backup';
import type { ID } from '../domain/types';
import { phoneSnapshot } from './backup';
import { pendingCount, syncOnce, syncSpace, type SyncResult } from './engine';
import { clearSpace, spaceLifecycle } from './spaceLifecycle';
import type { Remote } from './replicator';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * From perf/prototypes/half-pulled-edit.test.ts.txt (PR #93): an edit made between two pages of a
 * space's first pull regenerated the program from part of its set plans, and the ones it made
 * anew won over the real ones on every device. The edit is now refused below the screens, by
 * whatever tab or path it comes from.
 */

vi.setConfig({ testTimeout: 60_000 });

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);
beforeEach(async () => {
  await db.delete();
  await db.open();
});

/** What the sync run does after each round. */
const settle = async (r: SyncResult) => {
  for (const c of r.changedPrograms) await regenerate(c);
};

/**
 * A program in `space` (synced by `user`) with week 4's goal of its overhead press set by hand
 * and week 1 logged, as the trainer and client left it. Returns the exercise and that goal.
 */
async function programWithGoal(user: ID, space: ID) {
  const remote = server.remote(user, space);
  const pid = await createFromTemplate(TEST_TEMPLATE, 't');
  await syncSpace(db, remote, space, { settle }); // structure and plans go up first, as when a trainer builds it
  const ex = (await db.exercises.where('programId').equals(pid).toArray()).find((e) => e.name === 'overhead press')!;
  await setGoalOverride(`${ex.id}:w4:s1`, { weight: 80, reps: 5 }, 'week');
  for (const n of [1, 2, 3]) await logSet(`${ex.id}:w1:s${n}`, { weight: 45, reps: 12 });
  await syncSpace(db, remote, space, { settle });
  await new Promise((r) => setTimeout(r, 20));
  const goal = (await db.setPlans.get(`${ex.id}:w4:s1`))!;
  expect(goal.override).toBeDefined();
  return { pid, ex, goal };
}

/** `remote`, 40 rows a page (real ones are 1000), calling `between` once, before the second. */
function paged(remote: Remote<RecordKind>, between: () => Promise<void>): Remote<RecordKind> & { calls: number } {
  const r = {
    calls: 0,
    push: (rows: Parameters<Remote<RecordKind>['push']>[0]) => remote.push(rows),
    async pull(after: number, limit: number, kinds: readonly RecordKind[]) {
      r.calls++;
      if (r.calls === 2) await between();
      return remote.pull(after, r.calls === 1 ? 40 : limit, kinds);
    },
  };
  return r;
}

/** The goal as a phone that pulls the whole space now sees it. */
async function goalOnAnotherPhone(user: ID, space: ID, planId: ID) {
  const other = new LiftDB(`other-${Math.random()}`);
  await syncOnce(other, server.remote(user, space), space);
  const plan = await other.setPlans.get(planId);
  await other.delete();
  return plan;
}

it('an edit on a half-pulled program is refused, and the goal set by hand survives', async () => {
  const s = await server.newSpace();
  const { ex, goal } = await programWithGoal(s.trainer, s.space);

  await clearSpace(db); // the phone switches back to this space; the pull comes in pages
  const remote = paged(server.remote(s.trainer, s.space), async () => {
    // Between pages someone adds a set to the exercise on screen.
    expect(await db.setPlans.get(goal.id)).toBeUndefined();
    await expect(changeSetCount(ex.id, 1, 1, 'future')).rejects.toThrow(SpaceLoadingError);
  });
  await syncSpace(db, remote, s.space, { settle });
  expect(remote.calls).toBeGreaterThan(2);
  expect(db.loading).toBeUndefined();
  // Loaded, the same edit goes through, and the goal set by hand stays.
  await changeSetCount(ex.id, 1, 1, 'future');
  await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });

  expect((await goalOnAnotherPhone(s.trainer, s.space, goal.id))?.override).toEqual(goal.override);
  const other = new LiftDB('count-check');
  await syncOnce(other, server.remote(s.trainer, s.space), s.space);
  expect((await other.exercises.get(ex.id))?.weekSetCounts[1]).toBe(ex.defaultSets + 1);
  await other.delete();
});

it("another tab, which doesn't know the space is loading, can't edit it, back it up or plan a restore", async () => {
  const s = await server.newSpace();
  const { ex, goal } = await programWithGoal(s.trainer, s.space);

  // The tab that switches: its own connection to the same database. `db` stands for the other tab.
  const loader = new LiftDB(db.name);
  await clearSpace(loader, s.space);
  expect(db.loading).toBeUndefined();
  const remote = paged(server.remote(s.trainer, s.space), async () => {
    await expect(changeSetCount(ex.id, 1, 1, 'future')).rejects.toThrow(SpaceLoadingError);
    await expect(phoneSnapshot(db)).rejects.toThrow(/still loading/);
    await expect(localLookup(db)).rejects.toThrow(/still loading/);
  });
  // (No settle: regenerate writes through `db`, and settle's writes must be on the loader's own connection.)
  await syncSpace(loader, remote, s.space);
  loader.close();
  expect(remote.calls).toBeGreaterThan(2);

  expect((await goalOnAnotherPhone(s.trainer, s.space, goal.id))?.override).toEqual(goal.override);
  expect((await phoneSnapshot(db)).spaces[0]?.records.setPlans?.find((p) => p.id === goal.id)).toMatchObject({ override: goal.override });
});

it('programs made before signing in stay usable while the account’s own programs come down; those wait', async () => {
  const user = await server.newUser('individual');
  const life = spaceLifecycle(db, server.spaces(user));
  // Another phone of the account set the goal by hand.
  const personal = await life.personalSpace([]);
  await life.switchTo(personal);
  await syncSpace(db, server.remote(user, personal.id), personal.id);
  const { pid, ex, goal } = await programWithGoal(user, personal.id);

  // A new phone, with a program made on it before signing in.
  await db.delete();
  await db.open();
  const mine = await createFromTemplate(TEST_TEMPLATE, 'made here');
  const myEx = (await db.exercises.where('programId').equals(mine).toArray()).find((e) => e.name === 'overhead press')!;
  const { space } = await life.refresh();
  expect(space?.id).toBe(personal.id);
  const remote = paged(server.remote(user, personal.id), async () => {
    // Nothing of this phone's goes up till the load is done ("nothing waiting" means it's over).
    expect(await pendingCount(db)).toBeGreaterThan(0);
    expect(await db.programs.get(pid)).toBeDefined();
    expect(await db.setPlans.get(goal.id)).toBeUndefined();
    // The account's program, half here, can't change; the one made here can.
    await expect(changeSetCount(ex.id, 1, 1, 'future')).rejects.toThrow(SpaceLoadingError);
    await changeSetCount(myEx.id, 1, 1, 'future');
    await expect(exportProgram(pid)).rejects.toThrow(/still loading/);
    await expect(exportProgram(mine)).resolves.toMatchObject({ program: { name: 'made here' } });
    // So can one made now: nothing of it is on its way.
    const fresh = await createFromTemplate(TEST_TEMPLATE, 'made meanwhile');
    const freshEx = (await db.exercises.where('programId').equals(fresh).toArray()).find((e) => e.name === 'overhead press')!;
    await changeSetCount(freshEx.id, 1, 1, 'future');
  });
  await syncSpace(db, remote, personal.id, { settle });
  expect(remote.calls).toBeGreaterThan(2);
  expect(db.loading).toBeUndefined();

  expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
  expect((await db.exercises.get(myEx.id))?.weekSetCounts[1]).toBe(myEx.defaultSets + 1);
});

it('a restore planned against part of the space puts nothing older back once it has all arrived', async () => {
  const s = await server.newSpace();
  const pid = await createFromTemplate(TEST_TEMPLATE, 't');
  await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });
  // A backup from before the goal was set by hand.
  const file = await phoneSnapshot(db);
  await new Promise((r) => setTimeout(r, 20));
  const ex = (await db.exercises.where('programId').equals(pid).toArray()).find((e) => e.name === 'overhead press')!;
  await setGoalOverride(`${ex.id}:w4:s1`, { weight: 80, reps: 5 }, 'week');
  await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });
  const goal = (await db.setPlans.get(`${ex.id}:w4:s1`))!;

  // The phone switches back. Planned while part of it was here (nothing, say), the plan would
  // put back the older goal; it's applied once it has all arrived.
  await clearSpace(db, s.space);
  const stale = planRestore(() => undefined, file.spaces[0], {});
  expect(stale.put.some((p) => p.row.id === goal.id)).toBe(true);
  await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });
  expect(await applyRestore(stale)).toBe(0);
  await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });
  expect((await goalOnAnotherPhone(s.trainer, s.space, goal.id))?.override).toEqual(goal.override);
});

it('a program restored before signing in closes once the account’s copy of it starts coming down', async () => {
  const user = await server.newUser('individual');
  const life = spaceLifecycle(db, server.spaces(user));
  const personal = await life.personalSpace([]);
  await life.switchTo(personal);
  await syncSpace(db, server.remote(user, personal.id), personal.id);
  // A backup from before another phone of the account set the goal by hand.
  const pid = await createFromTemplate(TEST_TEMPLATE, 't');
  await syncSpace(db, server.remote(user, personal.id), personal.id, { settle });
  const file = await phoneSnapshot(db);
  await new Promise((r) => setTimeout(r, 20));
  const ex = (await db.exercises.where('programId').equals(pid).toArray()).find((e) => e.name === 'overhead press')!;
  await setGoalOverride(`${ex.id}:w4:s1`, { weight: 80, reps: 5 }, 'week');
  await syncSpace(db, server.remote(user, personal.id), personal.id, { settle });
  const goal = (await db.setPlans.get(`${ex.id}:w4:s1`))!;

  // A new phone: the backup restored before signing in, so the program is here, same ids.
  await db.delete();
  await db.open();
  await applyRestore(planRestore(() => undefined, file.spaces[0], {}));
  const other = (await db.exercises.where('programId').equals(pid).toArray()).find((e) => e.name !== 'overhead press')!;
  await life.refresh();
  const remote = paged(server.remote(user, personal.id), async () => {
    // Part of the account's copy is here: the program is no longer this phone's alone.
    expect(db.loading).toBeDefined();
    await expect(changeSetCount(other.id, 1, 1, 'future')).rejects.toThrow(SpaceLoadingError);
    expect((await listPrograms()).map((e) => e.program.id)).not.toContain(pid);
  });
  await syncSpace(db, remote, personal.id, { settle });
  expect(remote.calls).toBeGreaterThan(2);
  expect(db.loading).toBeUndefined();
  expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
  expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
});

it("a program still coming down doesn't show, and can't be copied, assigned or taken over by a write", async () => {
  const user = await server.newUser('individual');
  const life = spaceLifecycle(db, server.spaces(user));
  const personal = await life.personalSpace([]);
  await life.switchTo(personal);
  await syncSpace(db, server.remote(user, personal.id), personal.id);
  const { pid, ex, goal } = await programWithGoal(user, personal.id);

  // A new phone, with a program made on it before signing in.
  await db.delete();
  await db.open();
  const mine = await createFromTemplate(TEST_TEMPLATE, 'made here');
  await life.refresh();
  const remote = paged(server.remote(user, personal.id), async () => {
    const program = (await db.programs.get(pid))!;
    const incoming = (await db.exercises.where('programId').equals(pid).first())!;
    expect(program).toBeDefined();
    expect(incoming).toBeDefined();
    // Not listed, loaded, copied or read for assigning (runner.assignProgram reads it with mustLoad).
    expect((await listPrograms()).map((e) => e.program.id)).toEqual([mine]);
    expect(await loadProgram(pid)).toBeUndefined();
    await expect(mustLoad(pid)).rejects.toThrow(SpaceLoadingError);
    await expect(copyProgram(pid, { name: 'copy', isTemplate: false })).rejects.toThrow(SpaceLoadingError);
    // Its exercise can't be moved into an open program, nor its own program claimed with a
    // second add whose failure is caught.
    await expect(db.exercises.put({ ...incoming, programId: mine })).rejects.toThrow(SpaceLoadingError);
    await db.transaction('rw', db.programs, () => db.programs.add({ ...program }).catch(() => undefined));
    expect((await db.loadingNow())?.open).toEqual([mine]);
    await expect(changeSetCount(ex.id, 1, 1, 'future')).rejects.toThrow(SpaceLoadingError);
  });
  await syncSpace(db, remote, personal.id, { settle });
  expect(remote.calls).toBeGreaterThan(2);
  expect(db.loading).toBeUndefined();
  expect((await listPrograms()).map((e) => e.program.id).sort()).toEqual([mine, pid].sort());
  // Read for assigning as runner.assignProgram does, all of it in one transaction.
  await expect(db.transaction('r', [...TABLES], () => mustLoad(pid))).resolves.toMatchObject({ program: { id: pid } });
  expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
});
