import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, expect, it, vi } from 'vitest';
import { LiftDB, SpaceLoadingError, db, withoutSyncMark, type RecordKind } from '../db/db';
import { applyRestore, localLookup } from '../db/backup';
import { exportProgram } from '../db/io';
import { changeSetCount, copyProgram, createProgram, deleteProgram, finishDraft, getActivePrograms, listPrograms, listRecentlyDeleted, loadProgram, logSet, regenerate, setActiveProgram, setGoalOverride, updateProgram } from '../db/repo';
import { loadStatsInput } from '../db/stats';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { createFromTemplate } from '../db/templates';
import { planRestore } from '../domain/backup';
import type { Exercise, ID } from '../domain/types';
import { phoneSnapshot } from './backup';
import { pendingCount, syncOnce, syncSpace, type SyncResult } from './engine';
import { clearSpace, spaceLifecycle, type SpaceLifecycle } from './spaceLifecycle';
import type { Remote } from './replicator';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * From perf/prototypes/half-pulled-edit.test.ts.txt (PR #93): an edit made between two pages of a
 * space's first pull regenerated the program from part of its set plans, and the ones it made
 * anew won over the real ones on every device. Now a first load's pages are kept aside until the
 * last is in (Loading in db/db.ts): nothing of it shows or can be built on, from whatever tab or
 * path, and the phone's own programs aren't regenerated over what's coming.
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

/** `remote`, `first` rows on the first page (real ones are 1000), calling `between` once, before the second. */
function paged(remote: Remote<RecordKind>, between: () => Promise<void>, first = 40): Remote<RecordKind> & { calls: number } {
  const r = {
    calls: 0,
    push: (rows: Parameters<Remote<RecordKind>['push']>[0]) => remote.push(rows),
    async pull(after: number, limit: number, kinds: readonly RecordKind[]) {
      r.calls++;
      if (r.calls === 2) await between();
      return remote.pull(after, r.calls === 1 ? first : limit, kinds);
    },
  };
  return r;
}

/** An individual's account with its personal space shown on this phone, and the lifecycle to sign a new phone in with. */
async function individual() {
  const user = await server.newUser('individual');
  const life = spaceLifecycle(db, server.spaces(user));
  const personal = await life.personalSpace([]);
  await life.switchTo(personal);
  await syncSpace(db, server.remote(user, personal.id), personal.id);
  return { user, life, personal, remote: () => server.remote(user, personal.id) };
}

/** A new phone: nothing on it but what `before` puts there before signing in to the account (`life`). */
async function newPhone(life: SpaceLifecycle, before: () => Promise<void> = async () => {}) {
  await db.delete();
  await db.open();
  await before();
  await life.refresh();
}

const exerciseOf = async (pid: ID, name = 'overhead press') => (await db.exercises.where('programId').equals(pid).toArray()).find((e) => e.name === name)!;
const ids = (entries: { program: { id: ID } }[]) => entries.map((e) => e.program.id).sort();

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
    // Between pages someone adds a set to the exercise on screen: it isn't on the phone yet,
    // and writing it back from what the screen had is refused.
    expect(await db.exercises.get(ex.id)).toBeUndefined();
    expect(await db.setPlans.get(goal.id)).toBeUndefined();
    await changeSetCount(ex.id, 1, 1, 'future'); // finds nothing to change
    expect(await db.exercises.get(ex.id)).toBeUndefined();
    await expect(db.exercises.put({ ...ex, weekSetCounts: { 1: ex.defaultSets + 1 } })).rejects.toThrow(SpaceLoadingError);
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
    await expect(db.exercises.put({ ...ex, weekSetCounts: { 1: ex.defaultSets + 1 } })).rejects.toThrow(SpaceLoadingError);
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
  const { user, life, personal, remote: real } = await individual();
  // Another phone of the account set the goal by hand.
  const { pid, ex, goal } = await programWithGoal(user, personal.id);

  // A new phone, with a program made on it before signing in.
  let mine = '';
  await newPhone(life, async () => void (mine = await createFromTemplate(TEST_TEMPLATE, 'made here')));
  const myEx = await exerciseOf(mine);
  const remote = paged(real(), async () => {
    // Nothing of this phone's goes up till the load is done ("nothing waiting" means it's over).
    expect(await pendingCount(db)).toBeGreaterThan(0);
    // The account's program isn't here yet; the one made here is, and can change.
    expect(db.loadingSpace).toBe(false);
    expect(await db.programs.get(pid)).toBeUndefined();
    await expect(db.exercises.put({ ...ex })).rejects.toThrow(SpaceLoadingError);
    await changeSetCount(myEx.id, 1, 1, 'future');
    await expect(exportProgram(pid)).rejects.toThrow(/still loading/);
    await expect(exportProgram(mine)).resolves.toMatchObject({ program: { name: 'made here' } });
    // So can one made now, and it's planned as usual: nothing of it is on its way.
    const fresh = await createFromTemplate(TEST_TEMPLATE, 'made meanwhile');
    const freshEx = await exerciseOf(fresh);
    await changeSetCount(freshEx.id, 1, 1, 'future');
    expect(await db.setPlans.where('exerciseId').equals(freshEx.id).filter((p) => p.week === 1 && p.deletedAt === undefined).count()).toBe(freshEx.defaultSets + 1);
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

it('a program restored before signing in stays usable while the account’s copy of it comes down, and the newer of each record wins', async () => {
  const { user, life, personal, remote: real } = await individual();
  // A backup from before another phone of the account set the goal by hand.
  const pid = await createFromTemplate(TEST_TEMPLATE, 't');
  await syncSpace(db, real(), personal.id, { settle });
  const file = await phoneSnapshot(db);
  await new Promise((r) => setTimeout(r, 20));
  const ex = await exerciseOf(pid);
  await setGoalOverride(`${ex.id}:w4:s1`, { weight: 80, reps: 5 }, 'week');
  await syncSpace(db, real(), personal.id, { settle });
  const goal = (await db.setPlans.get(`${ex.id}:w4:s1`))!;

  // A new phone: the backup restored before signing in, so the program is here, same ids.
  await newPhone(life, async () => void (await applyRestore(planRestore(() => undefined, file.spaces[0], {}))));
  const other = (await db.exercises.where('programId').equals(pid).toArray()).find((e) => e.name !== 'overhead press')!;
  const remote = paged(real(), async () => {
    // Part of the account's copy is in, kept aside: the phone's own copy still shows and changes.
    expect(await db.staged.count()).toBeGreaterThan(0);
    expect((await db.loadingNow())?.arrived).toContain(pid);
    expect(db.loadingSpace).toBe(false);
    expect(ids(await listPrograms())).toEqual([pid]);
    await changeSetCount(other.id, 1, 1, 'future');
  });
  await syncSpace(db, remote, personal.id, { settle });
  expect(remote.calls).toBeGreaterThan(2);
  expect(db.loading).toBeUndefined();
  // The goal set by hand is newer than the backup's plan; the edit here is newer than the server's exercise.
  expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
  expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
  expect((await db.exercises.get(other.id))?.weekSetCounts[1]).toBe(other.defaultSets + 1);
});

it('a restored program isn’t regenerated over a goal still on its way, even before anything of it has come', async () => {
  const { user, life, personal, remote: real } = await individual();
  // Another program, made first: the first page is all its own.
  await createFromTemplate(TEST_TEMPLATE, 'another');
  await syncSpace(db, real(), personal.id, { settle });
  // Two of three sets of week 1 logged, and a backup of that.
  const pid = await createFromTemplate(TEST_TEMPLATE, 't');
  const ex = await exerciseOf(pid);
  for (const n of [1, 2]) await logSet(`${ex.id}:w1:s${n}`, { weight: 45, reps: 12 });
  await syncSpace(db, real(), personal.id, { settle });
  const file = await phoneSnapshot(db);
  await new Promise((r) => setTimeout(r, 20));
  // Another phone sets week 4's goal by hand.
  await setGoalOverride(`${ex.id}:w4:s1`, { weight: 80, reps: 5 }, 'week');
  await syncSpace(db, real(), personal.id, { settle });
  const goal = (await db.setPlans.get(`${ex.id}:w4:s1`))!;
  expect(goal.override).toBeDefined();

  await newPhone(life, async () => void (await applyRestore(planRestore(() => undefined, file.spaces[0], {}))));
  const remote = paged(
    real(),
    async () => {
      expect((await db.loadingNow())?.arrived ?? []).not.toContain(pid);
      // The third set, logged here: it stays, but the program isn't regenerated till it's all in.
      const before = await db.setPlans.get(goal.id);
      await logSet(`${ex.id}:w1:s3`, { weight: 45, reps: 12 });
      expect(await db.setPlans.get(goal.id)).toEqual(before);
    },
    10,
  );
  await syncSpace(db, remote, personal.id, { settle });
  expect(db.loading).toBeUndefined();
  expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
  expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
  expect(await db.setLogs.where('setPlanId').equals(`${ex.id}:w1:s3`).count()).toBe(1);
});

it("a program still coming down isn't on the phone: not listed, loaded, copied or reached by a write", async () => {
  const { user, life, personal, remote: real } = await individual();
  const { pid, ex, goal } = await programWithGoal(user, personal.id);
  const program = withoutSyncMark((await db.programs.get(pid))!);

  let mine = '';
  await newPhone(life, async () => void (mine = await createFromTemplate(TEST_TEMPLATE, 'made here')));
  const remote = paged(real(), async () => {
    const incoming = (await db.staged.toArray()).find((r) => r.kind === 'exercises' && (r.data as Exercise).programId === pid)!;
    expect(incoming).toBeDefined();
    expect(ids(await listPrograms())).toEqual([mine]);
    expect(await loadProgram(pid)).toBeUndefined();
    await expect(copyProgram(pid, { name: 'copy', isTemplate: false })).rejects.toThrow();
    // Its exercise can't be written into an open program, nor its own program made with a
    // second add whose failure is caught.
    await expect(db.exercises.put({ ...(incoming.data as Exercise), programId: mine })).rejects.toThrow(SpaceLoadingError);
    await db.transaction('rw', db.programs, () => db.programs.add({ ...program }).catch(() => undefined));
    expect(await db.programs.get(pid)).toBeUndefined();
    expect((await db.loadingNow())?.made).toBeUndefined();
  });
  await syncSpace(db, remote, personal.id, { settle });
  expect(remote.calls).toBeGreaterThan(2);
  expect(db.loading).toBeUndefined();
  expect(ids(await listPrograms())).toEqual([mine, pid].sort());
  expect((await db.exercises.get(ex.id))?.programId).toBe(pid);
  expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
});

it('a program can’t be made with the id of one whose records are arriving ahead of it', async () => {
  const { user, life, personal, remote: real } = await individual();
  const { pid, ex, goal } = await programWithGoal(user, personal.id);
  // Renamed since: its record comes after its exercises.
  await updateProgram(pid, { name: 'renamed' });
  await syncSpace(db, real(), personal.id, { settle });
  const program = withoutSyncMark((await db.programs.get(pid))!);

  await newPhone(life, async () => void (await createFromTemplate(TEST_TEMPLATE, 'made here')));
  const remote = paged(
    real(),
    async () => {
      expect(await db.staged.get(['programs', pid])).toBeUndefined();
      expect((await db.loadingNow())?.arrived).toContain(pid);
      // Another tab adds it, as a new program would be.
      const tab = new LiftDB(db.name);
      await expect(tab.programs.add({ ...program })).rejects.toThrow(SpaceLoadingError);
      tab.close();
      await changeSetCount(ex.id, 1, 1, 'future'); // finds nothing to change
      expect(await db.exercises.get(ex.id)).toBeUndefined();
      expect((await db.loadingNow())?.made ?? []).not.toContain(pid);
    },
    20,
  );
  await syncSpace(db, remote, personal.id, { settle });
  expect(db.loading).toBeUndefined();
  expect((await db.programs.get(pid))?.name).toBe('renamed');
  expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
});

it('calendar, progress and recently deleted show nothing of what’s arriving', async () => {
  const { user, life, personal, remote: real } = await individual();
  const { pid } = await programWithGoal(user, personal.id);
  // A deleted program that had training.
  const gone = await createFromTemplate(TEST_TEMPLATE, 'gone');
  await logSet(`${(await exerciseOf(gone)).id}:w1:s1`, { weight: 45, reps: 12 });
  await deleteProgram(gone);
  await syncSpace(db, real(), personal.id, { settle });
  expect((await listRecentlyDeleted()).map((p) => p.id)).toEqual([gone]);

  let mine = '';
  await newPhone(life, async () => void (mine = await createFromTemplate(TEST_TEMPLATE, 'made here')));
  // All of it in one page; the load ends with the next, empty one.
  const remote = paged(
    real(),
    async () => {
      expect(await db.staged.count()).toBeGreaterThan(0);
      // What the calendar and the progress tab read (both go by these tables).
      const stats = await loadStatsInput();
      expect(stats.programs.map((p) => p.id)).toEqual([mine]);
      expect(stats.logs).toEqual([]);
      expect(stats.workouts).toEqual([]);
      expect(await listRecentlyDeleted()).toEqual([]);
    },
    1000,
  );
  await syncSpace(db, remote, personal.id, { settle });
  expect((await loadStatsInput()).programs.map((p) => p.id).sort()).toEqual([mine, pid].sort());
  expect((await loadStatsInput()).logs.length).toBeGreaterThan(0);
  expect((await listRecentlyDeleted()).map((p) => p.id)).toEqual([gone]);
});

it('a newer active program on its way doesn’t move this phone’s own, nor stop a new one being made active', async () => {
  const { user, life, personal, remote: real } = await individual();
  const { pid } = await programWithGoal(user, personal.id);
  await setActiveProgram(pid);
  await syncSpace(db, real(), personal.id, { settle });
  const state = withoutSyncMark((await db.programStates.where('programId').equals(pid).first())!);

  let mine = '';
  await newPhone(life, async () => {
    mine = await createFromTemplate(TEST_TEMPLATE, 'made here');
    await setActiveProgram(mine);
  });
  // Meanwhile the account's program is made active again, on another phone: newer than this one's.
  const at = Date.now() + 1000;
  await server.ownerWrite(personal.id, { kind: 'programStates', id: state.id, data: { ...state, status: 'active', updatedAt: at }, updated_at: at });
  const remote = paged(
    real(),
    async () => {
      expect(await db.staged.get(['programStates', state.id])).toBeDefined();
      expect(ids(await getActivePrograms())).toEqual([mine]);
      const draft = await createProgram({ name: 'next block', weeks: 4, isTemplate: false, draft: true });
      await finishDraft(draft, true);
      expect(ids(await getActivePrograms())).toEqual([draft]);
    },
    1000,
  );
  await syncSpace(db, remote, personal.id, { settle });
  expect(db.loading).toBeUndefined();
  // All in: the newest choice of active program wins, as between any two phones.
  expect(ids(await getActivePrograms())).toEqual([pid]);
});
