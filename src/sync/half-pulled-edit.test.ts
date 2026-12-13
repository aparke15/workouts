import 'fake-indexeddb/auto';
import Dexie from 'dexie';
import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { LiftDB, SHOWN_SPACE, SPACE_LOADING, SpaceLoadingError, db, getSetting, setSetting, withoutSyncMark, type RecordKind } from '../db/db';
import { applyRestore, localLookup } from '../db/backup';
import { exportProgram } from '../db/io';
import { startOneOff } from '../db/oneOff';
import { changeSetCount, copyProgram, createProgram, deleteProgram, finishDraft, getActivePrograms, listPrograms, listRecentlyDeleted, loadProgram, logSet, nothingToShow, regenerate, setActiveProgram, setGoalOverride, updateProgram } from '../db/repo';
import { loadStatsInput } from '../db/stats';
import { quickSwap } from '../db/swap';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { createFromTemplate } from '../db/templates';
import { planRestore } from '../domain/backup';
import { ONE_OFFS_ID } from '../domain/oneOff';
import type { Exercise, ID, Setting } from '../domain/types';
import { showsLoading } from '../ui/hooks';
import { phoneSnapshot } from './backup';
import { cursorKey, pendingCount, syncOnce, syncSpace, type SyncResult } from './engine';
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
    // Between pages: the exercise is here, the goal set by hand isn't yet. Nothing of the space
    // is the phone's own, so it shows as loading, and adding a set to the exercise (which would
    // regenerate it from part of its plans) is refused, however it's reached.
    expect(db.loadingSpace).toBe(true);
    expect(await db.exercises.get(ex.id)).toBeDefined();
    expect(await db.setPlans.get(goal.id)).toBeUndefined();
    await expect(changeSetCount(ex.id, 1, 1, 'future')).rejects.toThrow(SpaceLoadingError);
    await expect(db.exercises.put({ ...ex, weekSetCounts: { 1: ex.defaultSets + 1 } })).rejects.toThrow(SpaceLoadingError);
    expect((await db.exercises.get(ex.id))?.weekSetCounts[1]).toBeUndefined();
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
      // The third set, logged here: it stays, and the program is regenerated from what's here.
      // Those plans are only worked out here (noted as such), so the server's copy of each wins
      // once it's all in: here the backup's goal, not the one set by hand.
      await logSet(`${ex.id}:w1:s3`, { weight: 45, reps: 12 });
      expect((await db.setPlans.get(goal.id))?.override).toBeUndefined();
      expect((await db.loadingNow())?.generated).toContain(goal.id);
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

// ---------- the fourth review ----------

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const livePlans = async (d: LiftDB, exerciseId: ID, week: number) => d.setPlans.where('exerciseId').equals(exerciseId).filter((p) => p.week === week && p.deletedAt === undefined).count();

/** `remote`, `first` rows on the first page; every later pull fails as if the connection dropped. */
function cutAfterFirst(remote: Remote<RecordKind>, first = 40): Remote<RecordKind> {
  let pages = 0;
  return {
    push: (rows) => remote.push(rows),
    async pull(after, _limit, kinds) {
      if (++pages > 1) throw new TypeError('Failed to fetch');
      return remote.pull(after, first, kinds);
    },
  };
}

/**
 * The same database as the app before this change (schema v9, main at ff0397a) would hold it:
 * every row and setting as they are now, but no loading setting (it didn't have one) and no
 * staged rows (nor their table). The next `db.open()` upgrades it.
 */
async function asV9(): Promise<void> {
  const rows: Record<string, unknown[]> = {};
  for (const t of db.tables) if (t.name !== 'staged') rows[t.name] = await t.toArray();
  rows.settings = (rows.settings as Setting[]).filter((s) => s.key !== SPACE_LOADING);
  const name = db.name;
  await db.delete();
  const old = new Dexie(name);
  old.version(1).stores({
    programs: 'id, updatedAt',
    days: 'id, programId, updatedAt',
    exercises: 'id, programId, dayId, updatedAt',
    setPlans: 'id, programId, exerciseId, [exerciseId+week], updatedAt',
    setLogs: 'id, programId, exerciseId, setPlanId, updatedAt',
    settings: 'key',
  });
  old.version(2).stores({
    programs: 'id, updatedAt, dirty',
    days: 'id, programId, updatedAt, dirty',
    exercises: 'id, programId, dayId, updatedAt, dirty',
    setPlans: 'id, programId, exerciseId, [exerciseId+week], updatedAt, dirty',
    setLogs: 'id, programId, exerciseId, setPlanId, updatedAt, dirty',
  });
  old.version(3).stores({ workouts: 'id, programId, endedAt, updatedAt, dirty' });
  old.version(4).stores({ programStates: 'id, programId, status, updatedAt, dirty' });
  old.version(5).stores({ bodyEntries: 'id, date, updatedAt, dirty', accountSettings: 'id, updatedAt, dirty' });
  old.version(6).stores({ timers: 'id, updatedAt, dirty' });
  old.version(7).stores({ exerciseNotes: 'id, programId, exerciseId, updatedAt, dirty' });
  old.version(8).stores({ checkIns: 'id, weekStart, updatedAt, dirty' });
  old.version(9).stores({ noteReplies: 'id, programId, exerciseId, updatedAt, dirty' });
  await old.open();
  expect(old.verno).toBe(9);
  expect(old.tables.map((t) => t.name)).not.toContain('staged');
  await old.transaction('rw', old.tables, async () => {
    for (const [table, list] of Object.entries(rows)) await old.table(table).bulkAdd(list);
  });
  old.close();
}

const showSpace = (space: ID) => setSetting(SHOWN_SPACE, JSON.stringify({ id: space, name: 'the space', role: 'trainer', personal: false, members: 1 }));

describe('a phone from before this change (schema v9)', () => {
  it('opens with no space shown, as it was', async () => {
    const pid = await createFromTemplate(TEST_TEMPLATE, 'mine');
    await asV9();
    await db.open();
    expect(db.verno).toBe(10);
    expect(await db.loadingNow()).toBeUndefined();
    expect(ids(await listPrograms())).toEqual([pid]);
    await changeSetCount((await exerciseOf(pid)).id, 1, 1, 'future');
  });

  it('opens holding its whole space: still usable, checked again from the start, and nothing here is lost', async () => {
    const s = await server.newSpace();
    const { pid, ex, goal } = await programWithGoal(s.trainer, s.space);
    await showSpace(s.space);
    // An edit here not yet pushed when the app updates.
    await changeSetCount(ex.id, 1, 1, 'future');
    expect(await pendingCount(db)).toBeGreaterThan(0);

    await asV9();
    await db.open();
    expect(db.verno).toBe(10);
    // Its pull may have been cut off, and nothing would show it: it's a first load again, with
    // everything here its own (usable meanwhile), from the start.
    expect(await db.loadingNow()).toEqual({ space: s.space, local: [pid] });
    expect(await getSetting(cursorKey(s.space))).toBeUndefined();
    expect(db.loadingSpace).toBe(false);
    expect(ids(await listPrograms())).toEqual([pid]);
    await changeSetCount(ex.id, 2, 1, 'future');

    await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });
    expect(db.loading).toBeUndefined();
    expect(await getSetting(cursorKey(s.space))).toBeDefined();
    expect(await pendingCount(db)).toBe(0);
    expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
    const other = new LiftDB(`other-${Math.random()}`);
    await syncOnce(other, server.remote(s.trainer, s.space), s.space);
    // Both edits: the one from before the update, and the one made while it was checked again.
    expect((await other.exercises.get(ex.id))?.weekSetCounts).toMatchObject({ 1: ex.defaultSets + 1, 2: ex.defaultSets + 2 });
    expect((await other.setPlans.get(goal.id))?.override).toEqual(goal.override);
    await other.delete();
  });

  it('cut off partway through its first pull: loaded again before an edit can lose a goal set by hand', async () => {
    const s = await server.newSpace();
    const { pid, ex, goal } = await programWithGoal(s.trainer, s.space);
    // That phone: its first pull cut off after one page, leaving the cursor and part of the
    // space, and (before this change) nothing to say so.
    await db.delete();
    await db.open();
    await showSpace(s.space);
    await expect(syncSpace(db, cutAfterFirst(server.remote(s.trainer, s.space)), s.space)).rejects.toThrow(/fetch/);
    expect(await db.programs.get(pid)).toBeDefined();
    expect(await db.exercises.get(ex.id)).toBeDefined();
    expect(await db.setPlans.get(goal.id)).toBeUndefined();
    await asV9();
    await db.open();
    expect(await db.loadingNow()).toEqual({ space: s.space, local: [pid] });
    expect(await getSetting(cursorKey(s.space))).toBeUndefined();

    // The edit that used to lose the goal: it goes through (the program shows, as it did), but
    // the plans it makes anew are only worked out here, and give way to the server's.
    await changeSetCount(ex.id, 1, 1, 'future');
    expect((await db.setPlans.get(goal.id))?.override).toBeUndefined();
    expect((await db.loadingNow())?.generated).toContain(goal.id);
    await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });
    expect(db.loading).toBeUndefined();
    expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
    expect((await goalOnAnotherPhone(s.trainer, s.space, goal.id))?.override).toEqual(goal.override);
    const other = new LiftDB(`other-${Math.random()}`);
    await syncOnce(other, server.remote(s.trainer, s.space), s.space);
    expect((await other.exercises.get(ex.id))?.weekSetCounts[1]).toBe(ex.defaultSets + 1);
    await other.delete();
  });
});

describe('signing in with programs on the phone', () => {
  /** An account whose program has week 4's goal set by hand, and a backup from before it was, with two sets of week 1 logged. */
  async function backupBeforeGoal() {
    const a = await individual();
    const pid = await createFromTemplate(TEST_TEMPLATE, 't');
    const ex = await exerciseOf(pid);
    for (const n of [1, 2]) await logSet(`${ex.id}:w1:s${n}`, { weight: 45, reps: 12 });
    await syncSpace(db, a.remote(), a.personal.id, { settle });
    const file = await phoneSnapshot(db);
    await sleep(20);
    await setGoalOverride(`${ex.id}:w4:s1`, { weight: 80, reps: 5 }, 'week');
    await syncSpace(db, a.remote(), a.personal.id, { settle });
    const goal = (await db.setPlans.get(`${ex.id}:w4:s1`))!;
    expect(goal.override).toBeDefined();
    // A new phone, the backup restored before signing in.
    await db.delete();
    await db.open();
    await applyRestore(planRestore(() => undefined, file.spaces[0], {}));
    return { ...a, pid, ex, goal };
  }

  it('a set logged before the space to show is known builds on nothing the server would lose', async () => {
    const { user, life, personal, remote: real, pid, ex, goal } = await backupBeforeGoal();
    // The sync run's first step, signed in with no space shown.
    await life.findingSpace();
    expect(await db.loadingNow()).toEqual({ space: '', local: [pid] });
    expect(db.loadingSpace).toBe(false);
    await logSet(`${ex.id}:w1:s3`, { weight: 45, reps: 12 });
    expect((await db.loadingNow())?.generated).toContain(goal.id);

    const { space } = await life.refresh();
    expect(space?.id).toBe(personal.id);
    // The load begun meanwhile is now the personal space's, with what it noted.
    expect(await db.loadingNow()).toMatchObject({ space: personal.id, local: [pid] });
    expect((await db.loadingNow())?.generated).toContain(goal.id);
    await syncSpace(db, real(), personal.id, { settle });
    expect(db.loading).toBeUndefined();
    expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
    expect((await goalOnAnotherPhone(user, personal.id, goal.id))?.override).toEqual(goal.override);
    expect(await db.setLogs.where('setPlanId').equals(`${ex.id}:w1:s3`).count()).toBe(1);
  });

  it('closed right after its space was settled, it carries on with what it had noted', async () => {
    const { life, personal, pid, ex, goal } = await backupBeforeGoal();
    await life.findingSpace();
    await logSet(`${ex.id}:w1:s3`, { weight: 45, reps: 12 });
    // enter settled the load as the personal space's, and the app closed before it stored that space.
    expect(await db.settleLoading(personal.id)).toBe(true);
    await life.refresh();
    expect(await db.loadingNow()).toMatchObject({ space: personal.id, local: [pid] });
    expect((await db.loadingNow())?.generated).toContain(goal.id);
  });

  it('with nothing on the phone, offline: nothing is loading, and a program can be made', async () => {
    const user = await server.newUser('individual');
    const life = spaceLifecycle(db, server.spaces(user));
    await life.findingSpace();
    expect(await db.loadingNow()).toBeUndefined();
    await createFromTemplate(TEST_TEMPLATE, 'made offline');
    // Then it goes to the personal space, as before.
    const { space } = await life.refresh();
    expect(space?.personal).toBe(true);
  });
});

describe('the phone’s own programs while the space loads', () => {
  it('a quick swap plans the replacement, so its sets can be logged, and they stay', async () => {
    const { user, life, personal, remote: real } = await individual();
    await programWithGoal(user, personal.id);
    let mine = '';
    await newPhone(life, async () => void (mine = await createFromTemplate(TEST_TEMPLATE, 'made here')));
    const myEx = await exerciseOf(mine);
    const sets = await livePlans(db, myEx.id, 1);
    expect(sets).toBeGreaterThan(0);
    let replacement = '';
    const remote = paged(real(), async () => {
      // Mid-workout: the exercise swapped for today, and its first set done.
      replacement = await quickSwap(myEx.id, 1, 'landmine press');
      expect(await livePlans(db, replacement, 1)).toBe(sets);
      await logSet(`${replacement}:w1:s1`, { weight: 45, reps: 10 });
    });
    await syncSpace(db, remote, personal.id, { settle });
    expect(remote.calls).toBeGreaterThan(2);
    expect(db.loading).toBeUndefined();
    expect(await livePlans(db, replacement, 1)).toBe(sets);
    expect(await livePlans(db, myEx.id, 1)).toBe(0);
    expect(await db.setLogs.where('exerciseId').equals(replacement).count()).toBe(1);
    const other = new LiftDB(`other-${Math.random()}`);
    await syncOnce(other, real(), personal.id);
    expect(await livePlans(other, replacement, 1)).toBe(sets);
    expect(await other.setLogs.where('exerciseId').equals(replacement).count()).toBe(1);
    await other.delete();
  });

  it('a one-off started after the account’s one-offs began arriving goes through, and both are kept', async () => {
    const { life, personal, remote: real } = await individual();
    const earlier = await startOneOff({ name: 'earlier one-off' });
    await syncSpace(db, real(), personal.id, { settle });
    await newPhone(life, async () => void (await createFromTemplate(TEST_TEMPLATE, 'made here')));
    let now = '';
    const remote = paged(
      real(),
      async () => {
        expect((await db.loadingNow())?.arrived).toContain(ONE_OFFS_ID);
        expect(await db.programs.get(ONE_OFFS_ID)).toBeUndefined();
        now = await startOneOff({ name: 'one-off now' });
        expect((await db.loadingNow())?.made).toContain(ONE_OFFS_ID);
        // It can still be written to: a day added to it.
        await startOneOff({ name: 'another now' });
      },
      1000,
    );
    await syncSpace(db, remote, personal.id, { settle });
    expect(db.loading).toBeUndefined();
    const days = (await db.days.where('programId').equals(ONE_OFFS_ID).toArray()).map((d) => d.id);
    expect(days).toEqual(expect.arrayContaining([earlier, now]));
    expect((await db.programs.get(ONE_OFFS_ID))?.deletedAt).toBeUndefined();
    const other = new LiftDB(`other-${Math.random()}`);
    await syncOnce(other, real(), personal.id);
    expect((await other.days.where('programId').equals(ONE_OFFS_ID).toArray()).map((d) => d.id)).toEqual(expect.arrayContaining([earlier, now]));
    await other.delete();
  });

  it('with only drafts, templates, deleted programs or one-offs here, screens say it’s loading, not "no programs yet"', async () => {
    const draft = await createProgram({ name: 'draft', weeks: 4, isTemplate: false, draft: true });
    const template = await createProgram({ name: 'template', weeks: 4, isTemplate: true });
    const gone = await createFromTemplate(TEST_TEMPLATE, 'gone');
    await deleteProgram(gone);
    await startOneOff({ name: 'one-off' });
    expect(await nothingToShow()).toBe(true);
    const loading = { space: 's', local: [draft, template, gone, ONE_OFFS_ID] };
    expect(showsLoading(loading, false, await nothingToShow())).toBe(true);
    // Not yet known: loading too, rather than a flash of "no programs yet".
    expect(showsLoading(loading, false, undefined)).toBe(true);
    // A program to show: the phone's own stay usable.
    await createFromTemplate(TEST_TEMPLATE, 'shown');
    expect(await nothingToShow()).toBe(false);
    expect(showsLoading(loading, false, await nothingToShow())).toBe(false);
    // Nothing of the phone's own, or the space not found yet: loading.
    expect(showsLoading({ space: 's' }, false, false)).toBe(true);
    expect(showsLoading(undefined, true, false)).toBe(true);
    expect(showsLoading(undefined, false, true)).toBe(false);
  });
});

describe('the merge, settling and the end of a load, all at once', () => {
  /** The account's program, and an exercise added to it on the server that has no set plans yet (they come from settling). */
  async function serverAddedExercise() {
    const a = await individual();
    const { pid, goal } = await programWithGoal(a.user, a.personal.id);
    const ex = withoutSyncMark((await db.exercises.where('programId').equals(pid).first())!);
    const at = Date.now();
    await server.ownerWrite(a.personal.id, { kind: 'exercises', id: 'added-on-the-server', data: { ...ex, id: 'added-on-the-server', name: 'added on the server', order: 99, updatedAt: at }, updated_at: at });
    let mine = '';
    await newPhone(a.life, async () => void (mine = await createFromTemplate(TEST_TEMPLATE, 'made here')));
    return { ...a, pid, goal, mine };
  }

  it('merged rows are the server’s (nothing to push), and what settling writes goes up', async () => {
    const { user, personal, remote: real, pid, mine } = await serverAddedExercise();
    const real_ = real();
    let first: { programDirty?: 1; exercisesDirty: number; added: number; addedDirty: number; minePending: number } | undefined;
    const remote: Remote<RecordKind> = {
      async push(rows) {
        first ??= {
          programDirty: (await db.recordTable('programs').get(pid))?.dirty,
          exercisesDirty: await db.recordTable('exercises').where('programId').equals(pid).filter((e) => e.dirty === 1).count(),
          added: await db.setPlans.where('exerciseId').equals('added-on-the-server').count(),
          addedDirty: await db.recordTable('setPlans').where('exerciseId').equals('added-on-the-server').filter((p) => p.dirty === 1).count(),
          minePending: await db.recordTable('exercises').where('programId').equals(mine).filter((e) => e.dirty === 1).count(),
        };
        return real_.push(rows);
      },
      pull: (after, limit, kinds) => real_.pull(after, limit, kinds),
    };
    await syncSpace(db, remote, personal.id, { settle });
    expect(db.loading).toBeUndefined();
    // At the first push after the load (its merge in a sync transaction nested in the load's).
    expect(first).toBeDefined();
    expect(first!.programDirty).toBeUndefined();
    expect(first!.exercisesDirty).toBe(0);
    expect(first!.added).toBeGreaterThan(0);
    expect(first!.addedDirty).toBe(first!.added);
    expect(first!.minePending).toBeGreaterThan(0);
    expect(await pendingCount(db)).toBe(0);
    const other = new LiftDB(`other-${Math.random()}`);
    await syncOnce(other, server.remote(user, personal.id), personal.id);
    expect(await other.setPlans.where('exerciseId').equals('added-on-the-server').count()).toBe(first!.added);
    await other.delete();
  });

  it('a settling that fails shows nothing of what came: it stays kept aside, and the next sync merges it', async () => {
    const { personal, remote: real, pid, mine, goal } = await serverAddedExercise();
    await expect(
      syncSpace(db, real(), personal.id, {
        async settle(r) {
          await settle(r);
          throw new Error('settling failed');
        },
      }),
    ).rejects.toThrow('settling failed');
    expect(await db.loadingNow()).toBeDefined();
    expect(await db.programs.get(pid)).toBeUndefined();
    expect(await db.exercises.get('added-on-the-server')).toBeUndefined();
    expect(await db.staged.get(['programs', pid])).toBeDefined();
    expect(ids(await listPrograms())).toEqual([mine]);
    await syncSpace(db, real(), personal.id, { settle });
    expect(db.loading).toBeUndefined();
    expect(await db.setPlans.where('exerciseId').equals('added-on-the-server').count()).toBeGreaterThan(0);
    expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
  });

  it('an edit waiting on the load’s last transaction comes after it, and is regenerated as usual', async () => {
    const { personal, remote: real, mine } = await serverAddedExercise();
    const myEx = await exerciseOf(mine);
    const goalWeight = async (week: number) => (await db.setPlans.get(`${myEx.id}:w${week}:s1`))?.goalWeight;
    const start = await goalWeight(2);
    // Two of week 1's three sets done above the top of the range; the third, which moves the
    // goals on, is logged while the load settles, outside its transaction.
    for (const n of [1, 2]) await logSet(`${myEx.id}:w1:s${n}`, { weight: 45, reps: 30 });
    expect(await goalWeight(2)).toBe(start);
    let edit: Promise<unknown> | undefined;
    // As it goes up, before any later round could regenerate it again.
    let atPush: number | undefined;
    const r = real();
    const remote: Remote<RecordKind> = {
      async push(rows) {
        await edit;
        atPush ??= await goalWeight(2);
        return r.push(rows);
      },
      pull: (after, limit, kinds) => r.pull(after, limit, kinds),
    };
    await syncSpace(db, remote, personal.id, {
      async settle(res) {
        edit ??= Dexie.ignoreTransaction(() => logSet(`${myEx.id}:w1:s3`, { weight: 45, reps: 30 }));
        await settle(res);
      },
    });
    await edit;
    expect(db.loading).toBeUndefined();
    expect(await db.setLogs.where('programId').equals(mine).count()).toBe(3);
    // The progression it made is there from the start, and the plans are what regenerating gives.
    expect(atPush).toBeGreaterThan(start!);
    expect(await goalWeight(2)).toBeGreaterThan(start!);
    const before = JSON.stringify(await db.setPlans.where('programId').equals(mine).sortBy('id'));
    await regenerate(mine);
    expect(JSON.stringify(await db.setPlans.where('programId').equals(mine).sortBy('id'))).toBe(before);
  });
});

describe('a load kept aside, like any pull', () => {
  it('closed halfway, it opens with the phone’s own programs usable and carries on from its cursor', async () => {
    const { user, life, personal, remote: real } = await individual();
    const { pid, goal } = await programWithGoal(user, personal.id);
    let mine = '';
    await newPhone(life, async () => void (mine = await createFromTemplate(TEST_TEMPLATE, 'made here')));
    await expect(syncSpace(db, cutAfterFirst(real()), personal.id, { settle })).rejects.toThrow(/fetch/);
    const staged = await db.staged.count();
    expect(staged).toBeGreaterThan(0);
    db.close();
    await db.open();
    expect(await db.loadingNow()).toMatchObject({ space: personal.id, local: [mine] });
    expect(db.loadingSpace).toBe(false);
    expect(await db.staged.count()).toBe(staged);
    expect(ids(await listPrograms())).toEqual([mine]);
    let from: number | undefined;
    const r = real();
    await syncSpace(db, { push: (rows) => r.push(rows), pull: (after, limit, kinds) => ((from ??= after), r.pull(after, limit, kinds)) }, personal.id, { settle });
    expect(from).toBeGreaterThan(0);
    expect(db.loading).toBeUndefined();
    expect(ids(await listPrograms())).toEqual([mine, pid].sort());
    expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
  });

  it('a newer copy from the server takes a record off the refused list', async () => {
    const { life, personal, remote: real } = await individual();
    const pid = await createFromTemplate(TEST_TEMPLATE, 't');
    await syncSpace(db, real(), personal.id, { settle });
    const file = await phoneSnapshot(db);
    await sleep(20);
    const ex = await exerciseOf(pid);
    await db.exercises.update(ex.id, { name: 'renamed elsewhere', updatedAt: Date.now() });
    await syncSpace(db, real(), personal.id, { settle });

    await newPhone(life, async () => void (await applyRestore(planRestore(() => undefined, file.spaces[0], {}))));
    // The backup's copy here was refused by the server: kept, not sent again.
    const key = `sync.refused:${personal.id}`;
    await db.syncWrite(() => db.recordTable('exercises').update(ex.id, { dirty: undefined }));
    await setSetting(key, JSON.stringify([{ kind: 'exercises', id: ex.id, reason: 'invalid' }]));
    await syncSpace(db, real(), personal.id, { settle });
    expect(db.loading).toBeUndefined();
    expect((await db.exercises.get(ex.id))?.name).toBe('renamed elsewhere');
    expect(await getSetting(key)).toBeUndefined();
  });

  it('resumed as a catch-up after an update, it doesn’t take again what it already has', async () => {
    const { user, life, personal, remote: real } = await individual();
    const { goal } = await programWithGoal(user, personal.id);
    await newPhone(life, async () => void (await createFromTemplate(TEST_TEMPLATE, 'made here')));
    // Every row comes; the last, empty page doesn't.
    const r = real();
    const cut: Remote<RecordKind> = {
      push: (rows) => r.push(rows),
      async pull(after, limit, kinds) {
        const rows = await r.pull(after, limit, kinds);
        if (!rows.length) throw new TypeError('Failed to fetch');
        return rows;
      },
    };
    await expect(syncSpace(db, cut, personal.id, { settle })).rejects.toThrow(/fetch/);
    const staged = await db.staged.count();
    expect(staged).toBeGreaterThan(0);
    // Saved by an app that didn't know note replies yet: the pull starts again from 0, as a catch-up.
    const key = cursorKey(personal.id);
    const saved = JSON.parse((await getSetting(key))!) as { rev: number; kinds: string[] };
    await setSetting(key, JSON.stringify({ rev: saved.rev, kinds: saved.kinds.filter((k) => k !== 'noteReplies') }));
    const seen: number[] = [];
    const stage = vi.spyOn(db, 'stage');
    await syncSpace(db, real(), personal.id, {
      async settle(res) {
        seen.push(res.pulled);
        await settle(res);
      },
    });
    // Rows of the kinds it knew, up to where it was, are already kept aside: none again.
    expect(stage.mock.calls.flatMap(([rows]) => rows)).toEqual([]);
    stage.mockRestore();
    expect(seen[0]).toBe(0);
    expect(await db.staged.count()).toBe(0);
    expect(db.loading).toBeUndefined();
    expect((await db.setPlans.get(goal.id))?.override).toEqual(goal.override);
  });

  it('a sync of one space doesn’t carry on another’s load, nor one whose space isn’t known yet', async () => {
    const s = await server.newSpace();
    await createFromTemplate(TEST_TEMPLATE, 't');
    await syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle });
    for (const other of ['another-space', '']) {
      await clearSpace(db, other || 'x');
      if (!other) await db.startLoading('', ['p']);
      await expect(syncSpace(db, server.remote(s.trainer, s.space), s.space, { settle })).rejects.toThrow(/another space/);
      expect(await getSetting(cursorKey(s.space))).toBeUndefined();
      expect(await db.programs.count()).toBe(0);
      expect(await db.staged.count()).toBe(0);
      expect((await db.loadingNow())?.space).toBe(other);
    }
  });
});
