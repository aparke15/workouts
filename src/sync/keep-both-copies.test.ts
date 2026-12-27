import 'fake-indexeddb/auto';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { applyRestore, localLookup, previewRestore } from '../db/backup';
import { LiftDB, RECORD_KINDS, RESTORED_GOAL, SHOWN_SPACE, db, getSetting, withoutSyncMark, type RecordKind } from '../db/db';
import { setExerciseNote } from '../db/notes';
import { addExercise, archiveExercise, endProgram, getActivePrograms, listPrograms, loadProgram, logSet, regenerate, setActiveProgram, setGoalOverride, updateProgram } from '../db/repo';
import { GoalConflict } from '../db/restoredGoals';
import { loadStatsInput } from '../db/stats';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { finishWorkout, startWorkout, storedSession } from '../db/workout';
import { trainingByDay } from '../domain/calendar';
import { effectiveGoal } from '../domain/goals';
import { isCopiedId, originOf } from '../domain/ids';
import { buildHistories, weeklySummary } from '../domain/stats';
import type { BaseRecord, ID, SetLog } from '../domain/types';
import { isValidRecord } from '../domain/validate';
import { phoneSnapshot } from './backup';
import { CLIENT_WRITABLE, pendingCount, syncSpace, type SyncResult } from './engine';
import type { Remote } from './replicator';
import { spaceLifecycle } from './spaceLifecycle';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * "Keep both copies" (#180): a first load whose restored goals conflict with training on the
 * server in a way picking sides can't settle used to stay loading for good. Now this phone's
 * version is saved as a device copy and the server's is taken, all in one transaction.
 */

vi.setConfig({ testTimeout: 30_000 });
let server: TestServer;
beforeAll(async () => { server = await TestServer.start(); }, START_TIMEOUT_MS);
afterAll(async () => { await server.pg.close(); });
const peer = new LiftDB('keep-both-peer');
const DAY = 86_400_000;
let time: number;
beforeEach(async () => {
  time = Date.UTC(2025, 0, 6, 12);
  vi.spyOn(Date, 'now').mockImplementation(() => time);
  await db.open();
});
afterEach(async () => {
  vi.restoreAllMocks();
  await peer.delete();
  await db.delete();
});

const settle = async (r: SyncResult) => {
  for (const id of r.changedPrograms) await regenerate(id);
};
/** Everything the server holds, by kind and id. */
async function stored(remote: Remote<RecordKind>) {
  const out = new Map<string, BaseRecord>();
  let after = 0;
  for (;;) {
    const page = await remote.pull(after, 1000, RECORD_KINDS);
    if (!page.length) return out;
    for (const r of page) {
      out.set(`${r.kind}:${r.id}`, r.data);
      after = Math.max(after, r.rev);
    }
  }
}
async function local(d = db) {
  const out: Record<string, BaseRecord[]> = {};
  for (const k of RECORD_KINDS) out[k] = (await d.recordTable(k).toArray()).map(withoutSyncMark);
  return out;
}
const json = (x: unknown) => JSON.parse(JSON.stringify(x));

interface Program { pid: ID; ex: ID; day: ID; goal: ID }

/**
 * An account whose block has week 1 trained (a finished workout with a note) and a goal of 60 set
 * by hand in week 4, backed up. `onServer` then changes it on another phone, with that goal at 80.
 * A new phone restores the backup before signing in, trains week 4 (`onDevice`), and starts its first load.
 */
async function stuck(onServer: (p: Program) => Promise<unknown>, onDevice: (p: Program) => Promise<unknown> = (p) => logSet(p.goal, { weight: 60, reps: 5 }), before: (p: Program) => Promise<unknown> = async () => {}) {
  const user = await server.newUser('individual');
  const spaces = server.spaces(user);
  const personal = await spaceLifecycle(db, spaces).personalSpace([]);
  await spaceLifecycle(db, spaces).switchTo(personal);
  const remote = server.remote(user, personal.id);
  await syncSpace(db, remote, personal.id, { settle });
  const day = TEST_TEMPLATE.days[0]!;
  const press = day.exercises!.find((e) => e.name === 'overhead press')!;
  const pid = await createFromTemplate({ ...TEST_TEMPLATE, weeks: 4, days: [{ ...day, exercises: [press] }] }, 'block');
  await setActiveProgram(pid);
  const { id: ex, dayId } = (await db.exercises.where('programId').equals(pid).first())!;
  const p: Program = { pid, ex, day: dayId, goal: `${ex}:w4:s1` };
  await startWorkout(pid, dayId, 1);
  for (const n of [1, 2, 3]) await logSet(`${ex}:w1:s${n}`, { weight: 45, reps: 12 });
  await setExerciseNote(ex, 1, 'felt easy');
  time += 60_000;
  await finishWorkout();
  await setGoalOverride(p.goal, { weight: 60, reps: 5 }, 'week');
  await before(p);
  await syncSpace(db, remote, personal.id, { settle });
  const file = await phoneSnapshot(db, personal);

  time += DAY;
  await setGoalOverride(p.goal, { weight: 80, reps: 5 }, 'week');
  await onServer(p);
  await syncSpace(db, remote, personal.id, { settle });
  const theirs = await stored(remote);

  await db.delete();
  await db.open();
  time += DAY;
  await applyRestore(previewRestore(await localLookup(), file.spaces[0]!, file.account));
  time += 1000;
  await onDevice(p);
  time += 1000;
  const life = spaceLifecycle(db, spaces);
  await life.refresh();
  const mine = await local();
  const sync = (opts: Partial<Parameters<typeof syncSpace>[3]> = {}, r = remote) => syncSpace(db, r, personal.id, { settle, ...opts });
  const review = async (opts: Parameters<typeof sync>[0] = {}): Promise<GoalConflict> => {
    const e = await sync(opts).catch((x: unknown) => x);
    if (!(e instanceof GoalConflict)) throw e;
    return e;
  };
  return { ...p, user, space: personal.id, remote, theirs, mine, sync, review };
}
type Stuck = Awaited<ReturnType<typeof stuck>>;

const copyOf = async (pid: ID, d = db) => (await d.programs.toArray()).filter((p) => isCopiedId(p.id) && originOf(p.id) === pid);
/** A program's rows without the ids, times and name a copy changes, references named by what they were copied from. */
const content = (rows: Record<string, BaseRecord[]>, pid: ID) =>
  json(Object.fromEntries(RECORD_KINDS.filter((k) => k !== 'programs' && k !== 'programStates').map((k) => [k, (rows[k] as (BaseRecord & { programId: ID; exerciseId?: ID; dayId?: ID; setPlanId?: ID })[])
    .filter((r) => r.programId === pid)
    .map((r) => ({ ...r, id: k === 'setLogs' ? undefined : originOf(r.id), programId: originOf(r.programId),
      ...(r.exerciseId && { exerciseId: originOf(r.exerciseId) }), ...(r.dayId && { dayId: originOf(r.dayId) }), ...(r.setPlanId && { setPlanId: originOf(r.setPlanId) }) }))
    .sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)))])));

async function checkBoth(s: Stuck) {
  expect(await db.loadingNow()).toBeUndefined();
  expect(await db.staged.count()).toBe(0);
  expect(await db.settings.where('key').startsWith(RESTORED_GOAL).count()).toBe(0);
  expect(await pendingCount(db)).toBe(0);
  const copies = await copyOf(s.pid);
  expect(copies).toHaveLength(1);
  const copy = copies[0]!;
  expect(copy.name).toBe('block (device copy 2025-01-08)');
  // This phone's version, whole, in the copy.
  expect(content(await local(), copy.id)).toEqual(content(s.mine, s.pid));
  // The server's, untouched, both there and here.
  const now = await stored(s.remote);
  const here = await local();
  for (const [key, row] of s.theirs) {
    expect(now.get(key)).toEqual(row);
    const [kind, ...id] = key.split(':');
    expect(json(here[kind!]!.find((r) => r.id === id.join(':')))).toEqual(row);
  }
  expect(here['setLogs']!.filter((l) => (l as SetLog).programId === s.pid)).toHaveLength([...s.theirs.keys()].filter((k) => k.startsWith('setLogs:')).length);
  // Everything uploaded, and valid on another device, which changes none of it.
  for (const k of RECORD_KINDS) for (const r of here[k]!) expect([k, isValidRecord(k, r)]).toEqual([k, true]);
  await peer.open();
  await syncSpace(peer, s.remote, s.space);
  expect(json(await local(peer))).toEqual(json(here));
  await s.sync();
  expect(json(await local())).toEqual(json(here));
  // The server's program stays current.
  expect((await getActivePrograms()).map((e) => e.program.id)).toEqual([s.pid]);
  return copy;
}

const archive = (p: Program) => archiveExercise(p.ex);
const perSide = (p: Program) => db.exercises.update(p.ex, { perSide: { weight: true }, updatedAt: time });

describe('each blocked reason', () => {
  it.each([
    ['archived on the server', archive, undefined, /safely/],
    ['per-side settings differ', perSide, undefined, /per-side/],
    ['archived here', async () => {}, async (p: Program) => { await logSet(p.goal, { weight: 60, reps: 5 }); await archiveExercise(p.ex); }, /safely/],
    ['a different set count', (p: Program) => db.exercises.update(p.ex, { weekSetCounts: { 4: 2 }, updatedAt: time }).then(() => regenerate(p.pid)), undefined, /safely/],
    ['deleted on the server', (p: Program) => db.programs.update(p.pid, { deletedAt: time, updatedAt: time }), undefined, /safely/],
  ] as const)('%s: keeps both and finishes the load', async (_name, onServer, onDevice, reason) => {
    const s = await stuck(onServer, onDevice);
    // Stuck: every sync ends in the same review, with nothing changed.
    await s.review();
    const review = await s.review();
    expect(review.blocked).toMatch(reason);
    expect(review.copies).toEqual(['block (device copy 2025-01-08)']);
    expect(json(await local())).toEqual(json(s.mine));
    expect(await db.loadingNow()).toMatchObject({ space: s.space });
    // Picking sides still can't settle it.
    await expect(s.sync({ resolution: { review, sides: ['incoming'] } })).rejects.toBeInstanceOf(GoalConflict);

    await s.sync({ resolution: { review, sides: 'copy' } });
    if (_name === 'deleted on the server') {
      expect(await loadProgram(s.pid)).toBeUndefined();
      const [copy] = await copyOf(s.pid);
      expect(content(await local(), copy!.id)).toEqual(content(s.mine, s.pid));
      // The original is gone from the lists, so the copy's training counts.
      expect((await loadStatsInput()).logs).toHaveLength(4);
      return;
    }
    const copy = await checkBoth(s);
    const plan = (id: ID) => db.setPlans.where('programId').equals(id).filter((x) => x.week === 4 && x.setNumber === 1).first();
    expect(effectiveGoal((await plan(copy.id))!).weight).toBe(60);
    expect(effectiveGoal((await plan(s.pid))!).weight).toBe(80);
  });

  it('a client is told why and offered no copy', async () => {
    const s = await stuck(archive);
    const shown = JSON.parse((await getSetting(SHOWN_SPACE))!);
    await db.settings.put({ key: SHOWN_SPACE, value: JSON.stringify({ ...shown, role: 'client', personal: false }) });
    const review = await s.review({ writable: CLIENT_WRITABLE });
    expect(review.copies).toEqual([]);
    await expect(s.sync({ writable: CLIENT_WRITABLE, resolution: { review, sides: 'copy' } })).rejects.toBeInstanceOf(GoalConflict);
    expect(await copyOf(s.pid)).toEqual([]);
    expect(json(await local())).toEqual(json(s.mine));
  });

  it("a review that picking sides can settle isn't offered a copy", async () => {
    const s = await stuck(async () => {});
    const review = await s.review();
    expect(review).toMatchObject({ blocked: undefined, copies: [] });
    await expect(s.sync({ resolution: { review, sides: 'copy' } })).rejects.toBeInstanceOf(GoalConflict);
    expect(await copyOf(s.pid)).toEqual([]);
  });
});

describe('nothing is lost', () => {
  it('keeps both versions of one log, and counts the set once, as the server has it', async () => {
    const s = await stuck((p) => logSet(p.goal, { weight: 80, reps: 5 }), (p) => logSet(p.goal, { weight: 60, reps: 6 }), (p) => logSet(p.goal, { weight: 55, reps: 5 }));
    const review = await s.review();
    expect(review.blocked).toMatch(/safely/);
    await s.sync({ resolution: { review, sides: 'copy' } });
    const copy = await checkBoth(s);
    const logs = await db.setLogs.filter((l) => l.week === 4).toArray();
    expect(logs.map((l) => [l.programId, l.actualWeight, l.actualReps]).sort()).toEqual([[s.pid, 80, 5], [copy.id, 60, 6]].sort());
    expect((await loadStatsInput()).logs.filter((l) => l.week === 4)).toMatchObject([{ programId: s.pid, actualWeight: 80 }]);
  });

  it('counts a set logged separately on each side once; one only this phone has still counts', async () => {
    const s = await stuck(async (p) => { await logSet(p.goal, { weight: 80, reps: 5 }); await perSide(p); },
      async (p) => { await logSet(p.goal, { weight: 60, reps: 5 }); await logSet(`${p.ex}:w4:s2`, { weight: 50, reps: 5 }); });
    await s.sync({ resolution: { review: await s.review(), sides: 'copy' } });
    const copy = await checkBoth(s);
    const stats = await loadStatsInput();
    expect(stats.logs.filter((l) => l.week === 4).map((l) => [l.programId, l.actualWeight]).sort()).toEqual([[s.pid, 80], [copy.id, 50]].sort());
    // Week 1's workout and its three sets are in both programs, and count once.
    expect(stats.logs.filter((l) => l.week === 1)).toHaveLength(3);
    expect(stats.workouts).toMatchObject([{ programId: s.pid }]);
    expect(weeklySummary(stats, 1, time)).toMatchObject([{ workouts: 1, sets: 5 }]);
    expect([...buildHistories(stats).values()][0]!.sessions.filter((x) => x.week === 1)).toHaveLength(1);
    const calendar = trainingByDay({ workouts: await db.workouts.toArray(), days: await db.days.toArray(), programs: await db.programs.toArray(), exercises: await db.exercises.toArray(), logs: await db.setLogs.toArray() });
    expect([...calendar.values()].flat().map((d) => [d.programId, d.week])).toEqual([[s.pid, 1], [s.pid, 4], [copy.id, 4]]);
    // New training in the copy is its own: it counts.
    const plan = (await db.setPlans.where('programId').equals(copy.id).filter((x) => x.week === 2).first())!;
    await logSet(plan.id, { weight: 50, reps: 8 });
    expect((await loadStatsInput()).logs.filter((l) => l.week === 2)).toMatchObject([{ programId: copy.id }]);
    // Each program shows all of its own training, and is on its own week.
    expect((await loadProgram(copy.id))!.logs.filter((l) => l.week === 1)).toHaveLength(3);
    expect((await loadProgram(copy.id))!.currentWeek).toBe(2);
  });

  it('copies of a copy still count once', async () => {
    const s = await stuck(archive);
    await s.sync({ resolution: { review: await s.review(), sides: 'copy' } });
    const [copy] = await copyOf(s.pid);
    const { deviceVersions, keepDeviceVersions } = await import('../db/deviceCopy');
    const staged = [...await stored(s.remote)].map(([k, data]) => ({ kind: k.split(':')[0] as RecordKind, id: data.id, rev: 1, updated_at: data.updatedAt, data }));
    const before = (await loadStatsInput()).logs.length;
    await db.syncWrite(async () => {
      await keepDeviceVersions(db, await deviceVersions(db, [copy!.id], staged), staged);
      for (const r of staged) await db.recordTable(r.kind).put(r.data);
    });
    expect((await copyOf(s.pid)).map((p) => p.name)).toEqual(['block (device copy 2025-01-08)', 'block (device copy 2025-01-08)']);
    expect((await loadStatsInput()).logs).toHaveLength(before);
  });

  it('a workout running on this version carries on in the copy', async () => {
    const s = await stuck(archive, async (p) => { await startWorkout(p.pid, p.day, 4); await logSet(p.goal, { weight: 60, reps: 5 }); });
    await s.sync({ resolution: { review: await s.review(), sides: 'copy' } });
    const [copy] = await copyOf(s.pid);
    const session = (await storedSession())!;
    expect(session).toMatchObject({ programId: copy!.id, week: 4, spaceId: s.space });
    expect(await db.days.get(session.dayId)).toMatchObject({ programId: copy!.id });
  });

  it('other programs here merge as usual', async () => {
    let other = '';
    const s = await stuck(archive, async (p) => {
      await logSet(p.goal, { weight: 60, reps: 5 });
      other = await createFromTemplate(TEST_TEMPLATE, 'made here');
    });
    const review = await s.review();
    expect(review.copies).toHaveLength(1);
    await s.sync({ resolution: { review, sides: 'copy' } });
    await checkBoth(s);
    expect(await loadProgram(other)).toMatchObject({ program: { name: 'made here' } });
  });
});

describe('which program is current', () => {
  it("stays the server's, even with another made current here", async () => {
    let other = '';
    const s = await stuck(archive, async (p) => {
      await logSet(p.goal, { weight: 60, reps: 5 });
      other = await createFromTemplate(TEST_TEMPLATE, 'made here');
      await setActiveProgram(other);
    });
    await s.sync({ resolution: { review: await s.review(), sides: 'copy' } });
    await checkBoth(s);
    expect((await listPrograms()).filter((e) => e.program.id !== s.pid).map((e) => e.status)).toEqual(['inactive', 'inactive']);
  });

  it('a version ended here stays ended in the copy, its goals as they were', async () => {
    const s = await stuck(archive, async (p) => { await logSet(p.goal, { weight: 60, reps: 5 }); await endProgram(p.pid); });
    await s.sync({ resolution: { review: await s.review(), sides: 'copy' } });
    const copy = await checkBoth(s);
    expect((await listPrograms()).find((e) => e.program.id === copy.id)?.status).toBe('ended');
  });
});

describe('all or nothing', () => {
  it('a failure partway leaves this phone as it was, and a retry makes one copy', async () => {
    const s = await stuck(archive);
    const review = await s.review();
    const marks = await db.settings.where('key').startsWith(RESTORED_GOAL).toArray();
    const push = vi.fn(s.remote.push);
    await expect(s.sync({ resolution: { review, sides: 'copy' }, async settle(r) {
      await settle(r);
      expect(await copyOf(s.pid)).toHaveLength(1);
      throw new Error('cut off');
    } }, { ...s.remote, push })).rejects.toThrow('cut off');
    db.close();
    await db.open();
    expect(json(await local())).toEqual(json(s.mine));
    expect(await db.settings.where('key').startsWith(RESTORED_GOAL).toArray()).toEqual(marks);
    expect(await db.loadingNow()).toMatchObject({ space: s.space });
    expect(push).not.toHaveBeenCalled();
    await s.sync({ resolution: { review: await s.review(), sides: 'copy' } });
    await checkBoth(s);
    // Confirmed again, from this tab or another: too late to make a second.
    await expect(s.sync({ resolution: { review, sides: 'copy' } })).rejects.toThrow(/review again/);
    expect(await copyOf(s.pid)).toHaveLength(1);
  });

  it('two confirmations at once make one copy', async () => {
    const s = await stuck(archive);
    const review = await s.review();
    const results = await Promise.allSettled([1, 2].map(() => s.sync({ resolution: { review, sides: 'copy' } })));
    expect(results.some((r) => r.status === 'fulfilled')).toBe(true);
    await s.sync();
    await checkBoth(s);
  });

  it('an upload cut off partway never gives another device part of the copy', async () => {
    const s = await stuck(archive);
    const review = await s.review();
    let left = 2;
    const cut: Remote<RecordKind> = { ...s.remote, async push(rows) {
      if (left-- === 0) throw new Error('offline');
      return s.remote.push(rows);
    } };
    await expect(s.sync({ resolution: { review, sides: 'copy' } }, cut)).rejects.toThrow('offline');
    // Decided and saved: only the upload is left.
    expect(await db.loadingNow()).toBeUndefined();
    await peer.open();
    await syncSpace(peer, s.remote, s.space);
    expect(await peer.programs.count()).toBe(1);
    expect(await peer.exercises.count()).toBeGreaterThan(1);
    await s.sync();
    await checkBoth(s);
  });
});

describe('a stale review is refused, with a fresh one', () => {
  it.each([
    ['a set logged here', (s: Stuck) => logSet(`${s.ex}:w4:s2`, { weight: 50, reps: 5 })],
    ['a rename here', (s: Stuck) => updateProgram(s.pid, { name: 'renamed' })],
    ['a note here', (s: Stuck) => setExerciseNote(s.ex, 4, 'hard')],
    ['an exercise added here', (s: Stuck) => addExercise(s.day, { name: 'dip', metric: 'reps_only', repRange: '10', defaultSets: 1, progression: { type: 'none', increment: 0, unit: 'lb' }, restSeconds: 60 })],
    ['a change on the server', async (s: Stuck) => {
      const row = s.theirs.get(`exercises:${s.ex}`)!;
      await s.remote.push([{ kind: 'exercises', id: s.ex, updated_at: time, data: { ...row, updatedAt: time } }]);
    }],
  ])('%s', async (_name, change) => {
    const s = await stuck(archive);
    const review = await s.review();
    time += 1000;
    await change(s);
    const before = json(await local());
    const fresh = await s.review({ resolution: { review, sides: 'copy' } });
    expect(fresh.message).toMatch(/changed.*review again/);
    expect(json(await local())).toEqual(before);
    expect(await copyOf(s.pid)).toEqual([]);
    await s.sync({ resolution: { review: fresh, sides: 'copy' } });
    expect(await copyOf(s.pid)).toHaveLength(1);
    expect(await db.loadingNow()).toBeUndefined();
  });
});

it("restoring a file with the same conflict offers no copy, and doesn't mention one", async () => {
  const s = await stuck(archive);
  await s.sync({ resolution: { review: await s.review(), sides: 'copy' } });
  // On a phone that never signed in: restore the older file, train, then restore the newer one.
  const file = await phoneSnapshot(db);
  const older = structuredClone(file);
  const exercise = older.spaces[0]!.records.exercises!.find((e) => e.id === s.ex)!;
  delete exercise.deletedAt;
  for (const p of older.spaces[0]!.records.setPlans!.filter((x) => x.id === s.goal)) Object.assign(p, { updatedAt: p.updatedAt - 5000, override: { weight: 60, reps: 5, propagate: false } });
  exercise.updatedAt -= 5000;
  await db.delete();
  await db.open();
  await applyRestore(previewRestore(await localLookup(), older.spaces[0]!, older.account));
  await logSet(s.goal, { weight: 60, reps: 5 });
  const e = await applyRestore(previewRestore(await localLookup(), file.spaces[0]!, file.account)).catch((x: unknown) => x);
  expect(e).toBeInstanceOf(GoalConflict);
  expect(e).toMatchObject({ blocked: expect.not.stringMatching(/keep both|copy/), copies: [] });
});
