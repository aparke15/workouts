import 'fake-indexeddb/auto';
import { GoalConflict, GoalsChanged, resolveTraining, type GoalResolution } from '../db/restoredGoals';
import { afterAll, afterEach, beforeAll, beforeEach, expect, it, vi } from 'vitest';
import { undoable, type Undo } from '../db/undo';
import { applyRestore, localLookup, previewRestore } from '../db/backup';
import { RESTORED_GOAL, restoredGoalKey, db, getSetting, LiftDB, SHOWN_SPACE, type RecordKind } from '../db/db';
import { archiveExercise, changeSetCount, clearGoalOverride, loadProgram, logSet, regenerate, setGoalOverride } from '../db/repo';
import { quickSwap } from '../db/swap';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { restoreTarget } from '../domain/backup';
import { effectiveGoal } from '../domain/goals';
import type { SetPlan } from '../domain/types';
import { phoneSnapshot } from './backup';
import { cursorKey, pendingCount, syncSpace, type SyncResult } from './engine';
import type { Remote } from './replicator';
import { spaceLifecycle } from './spaceLifecycle';
import { pageStored, TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

vi.setConfig({ testTimeout: 30_000 });
let server: TestServer;
beforeAll(async () => { server = await TestServer.start(); }, START_TIMEOUT_MS);
afterAll(async () => { await server.pg.close(); });
const peer = new LiftDB('restored-goals-peer');
const epoch = Date.UTC(2025, 0, 1);
let time: number;
beforeEach(async () => {
  time = epoch;
  vi.spyOn(Date, 'now').mockImplementation(() => time);
  await db.open();
});
afterEach(async () => {
  vi.restoreAllMocks();
  await peer.delete();
  await db.delete();
});

async function settle(r: SyncResult) {
  expect(r.refused).toBe(0);
  for (const id of r.changedPrograms) await regenerate(id);
}

const revision = async (space: string, d = db) => JSON.parse((await getSetting(cursorKey(space), d))!).rev as number;
const sets = [1, 2, 3];
const resolutions = ['trained siblings file local', 'trained siblings file incoming', 'trained siblings sync local', 'trained siblings sync incoming'] as const;
type Case = typeof resolutions[number] | 'trained siblings stale' | 'trained siblings plain' | 'trained siblings conflict' | 'trained siblings sync' | 'trained siblings file' | 'second stale' | 'reuse' | 'late undo' | 'archived' | 'second restore' | 'server log' | 'reopen' | 'undo' | 'propagate' | 'reaffirm' | 'undo clear' | 'frozen' | 'untouched' | 'signed out' | 'discovery' | 'staged' | 'no prior override' | 'clear' | 'progression' | 'swap' | 'reswap';

/**
 * Which goals have a time (docs/adr/0012). A backup from before goals had one is 'server', and with
 * a server from before then too, 'none'. 'newer row' is a file from a phone that worked its goals
 * out after the server's goal was chosen, without having seen it. In 'file' the file's goal is the later.
 */
type Times = 'both' | 'server' | 'none' | 'newer row' | 'file';

async function run(scenario: Case, { undoRestore = false, times = 'both' as Times } = {}) {
  const user = await server.newUser('individual');
  const spaces = server.spaces(user);
  const source = spaceLifecycle(db, spaces);
  const personal = await source.personalSpace([]);
  const space = personal.id;
  const real = server.remote(user, space);
  await source.switchTo(personal);
  await syncSpace(db, real, space, { settle });

  // One exercise so completing all three sets really moves the program into week two.
  const day = TEST_TEMPLATE.days[0]!;
  const press = day.exercises!.find(e => e.name === 'overhead press')!;
  const pid = await createFromTemplate({ ...TEST_TEMPLATE, weeks: 4, days: [{ ...day, exercises: [press] }] }, 'synthetic');
  const ex = (await db.exercises.where('programId').equals(pid).first())!.id;
  const goal = ex + (scenario === 'frozen' ? ':w2:s1' : ':w4:s1');
  let undo: Undo | undefined;
  const plan = async (d = db) => (await d.setPlans.get(goal))!;
  const manual = !['progression', 'trained siblings plain', 'trained siblings conflict'].includes(scenario);
  const choose = (weight: number) => setGoalOverride(goal, { weight, reps: 5 }, 'week');
  time += 1000;
  let replacement = '';
  if (scenario === 'reswap') replacement = await quickSwap(ex, 1, 'incline press', 25);
  if (manual && scenario !== 'no prior override') await choose(60);
  await syncSpace(db, real, space, { settle });
  const file = await phoneSnapshot(db, personal);
  const older = await plan();
  time += 1000;
  if (scenario === 'reuse') {
    await changeSetCount(ex, 4, -3, 'week');
    await changeSetCount(ex, 4, 3, 'week');
    expect((await plan()).createdAt).toBeGreaterThan(older.createdAt);
  }
  if (manual) await choose(80);
  if (scenario === 'archived') await archiveExercise(ex);
  const siblings = scenario.startsWith('trained siblings');
  if (siblings) await logSet(ex + ':w4:s2', { weight: 45, reps: 5 });
  if (scenario === 'server log') await logSet(goal, { weight: 80, reps: 5 });
  await syncSpace(db, real, space, { settle });
  const newer = await plan();
  const inFile = file.spaces[0]!.records.setPlans! as SetPlan[];
  const fileGoal = inFile.find(p => p.id === goal)!;
  if (times === 'server' || times === 'none') for (const p of inFile) delete p.overrideAt;
  if (times === 'newer row') fileGoal.updatedAt = newer.updatedAt + 500;
  if (times === 'file') fileGoal.overrideAt = newer.overrideAt! + 500;
  if (times === 'none') await server.pg.query(`update public.records set data = data - 'overrideAt' where space_id = $1`, [space]);
  const side = scenario.endsWith(' local') ? 'local' : scenario.endsWith(' incoming') ? 'incoming' : undefined;
  const second = scenario.startsWith('trained siblings file ') || scenario === 'second restore' || scenario === 'second stale' || scenario === 'trained siblings file' || scenario === 'trained siblings stale' ? await phoneSnapshot(db, personal) : undefined;
  if (times === 'none') for (const p of (second?.spaces[0]!.records.setPlans ?? []) as SetPlan[]) delete p.overrideAt;
  const head = await revision(space);
  if (manual) {
    expect(older.override?.weight).toBe(scenario === 'no prior override' ? undefined : 60);
    expect(newer.override?.weight).toBe(80);
    expect(newer.updatedAt).toBeGreaterThan(older.updatedAt);
  }

  await db.delete();
  await db.open();
  time += 1000;
  const section = file.spaces[0]!;
  expect(restoreTarget(section, { syncOn: false })).toMatchObject({ ok: true, asClient: false });
  const preview = previewRestore(await localLookup(), section, file.account);
  expect(await applyRestore(preview)).toBe(preview.put.length);
  expect(await plan()).toMatchObject({ updatedAt: fileGoal.updatedAt, goalWeight: 45, dirty: 1 });
  // A goal from before goals had a time doesn't get one by being restored.
  expect((await plan()).overrideAt).toBe(fileGoal.overrideAt);
  expect((await plan()).override).toEqual(older.override);
  expect(await getSetting(cursorKey(space))).toBeUndefined();

  expect(await db.settings.get(restoredGoalKey(goal))).toBeDefined();

  async function edit() {
    time += 1000;
    if (scenario === 'untouched' || scenario === 'server log') return;
    if (scenario === 'archived') {
      await logSet(goal, { weight: 60, reps: 5 });
      return;
    }
    if (scenario === 'late undo') {
      undo = (await undoable(() => clearGoalOverride(goal))).undo;
      return;
    }
    if (scenario === 'reaffirm') {
      await choose(60);
    } else if (scenario === 'propagate') {
      await setGoalOverride(ex + ':w3:s1', { weight: 65, reps: 5 }, 'future');
      expect((await plan()).override).toBeUndefined();
    } else if (scenario === 'clear') {
      await clearGoalOverride(goal);
      expect((await plan()).override).toBeUndefined();
    } else if (scenario === 'swap' || scenario === 'reswap') {
      // A second swap of an unlogged replacement reuses its IDs. Server-first would
      // keep the old 25 lb goals, which settling cannot repair after the week closes.
      const previous = replacement;
      replacement = await quickSwap(previous || ex, 1, 'landmine press', 35);
      if (previous) expect(replacement).toBe(previous);
      await checkSwap(db, false);
      for (const n of sets) await logSet(replacement + ':w1:s' + n, { weight: 35, reps: 10 });
      expect((await loadProgram(pid))?.currentWeek).toBe(2);
      return;
    } else {
      if (scenario === 'undo clear') {
        const action = await undoable(() => clearGoalOverride(goal));
        await action.undo();
        expect(await db.settings.get(restoredGoalKey(goal))).toBeDefined();
      }
      for (const n of sets) {
        const log = () => logSet(ex + ':w1:s' + n, { weight: 45, reps: 12 });
        if (scenario === 'undo' && n === 3) undo = (await undoable(log)).undo;
        else await log();
      }
      if (side || scenario === 'trained siblings conflict') await logSet(ex + ':w4:s3', { weight: 50, reps: 5 });
      if (scenario === 'frozen') await logSet(goal, { weight: 60, reps: 5 });
      expect((await plan()).goalWeight).toBe(50);
      expect((await plan()).override).toEqual(older.override);
      if (scenario === 'progression') {
        await logSet(ex + ':w2:s1', { weight: 50, reps: 9 });
        await checkProgression(db);
      }
    }
    expect((await plan()).updatedAt).toBeGreaterThan(newer.updatedAt);
  }

  async function checkSiblings(d: LiftDB) {
    await checkLog(d, ex + ':w4:s2', 45, 5);
    const week = await d.setPlans.bulkGet(sets.map(n => ex + ':w4:s' + n));
    expect(week.map(p => p?.goalWeight)).toEqual([45, 45, 45]);
    expect(week.map(p => p && effectiveGoal(p).weight)).toEqual([manual ? 80 : 45, 45, 45]);
    expect((await d.setPlans.get(ex + ':w2:s2'))?.goalWeight).toBe(50);
  }

  async function reviewConflict(attempt: Promise<unknown>): Promise<GoalResolution> {
    const review = await attempt.catch(e => e);
    if (!(review instanceof GoalConflict)) throw review;
    expect(review.blocked).toBeUndefined();
    expect(review.groups).toMatchObject([{ exercise: 'overhead press', week: 4, unit: 'lb',
      sets: sets.map(setNumber => ({
        local: { setNumber, goalWeight: 50 }, incoming: { setNumber, goalWeight: 45 },
      })),
    }]);
    expect(review.groups[0]!.sets[0]!.local.override!.weight).toBe(60);
    expect(review.groups[0]!.sets[0]!.incoming.override!.weight).toBe(80);
    return { review, sides: [side!] };
  }

  async function checkDecision(d: LiftDB) {
    const week = await d.setPlans.bulkGet(sets.map(n => ex + ':w4:s' + n));
    expect(week.map(p => p?.goalWeight)).toEqual(side === 'local' ? [50, 50, 50] : [45, 45, 45]);
    expect(week[0]?.override?.weight).toBe(side === 'local' ? 60 : 80);
    await checkLog(d, ex + ':w4:s2', 45, 5);
    await checkLog(d, ex + ':w4:s3', 50, 5);
  }

  if (second) {
    if (undoRestore) await logSet(goal, { weight: 60, reps: 5 });
    else if (scenario !== 'trained siblings stale') await edit();
    const again = () => localLookup().then(local => previewRestore(local, second.spaces[0], second.account));
    let next = await again();
    if (undoRestore) {
      const conflict = async (): Promise<GoalResolution> => {
        const review = await applyRestore(next).catch(e => e);
        if (!(review instanceof GoalConflict)) throw review;
        expect(review.blocked).toBeUndefined();
        return { review, sides: [side!] };
      };
      const resolution = await conflict();
      const action = await undoable(() => applyRestore(next, resolution));
      time += 1000;
      await action.undo();
      next = await again();
      expect(next.put.map(p => p.kind)).toEqual(['setPlans']);
      // An actually newer same-ID log would undo the deletion. Choosing
      // goals alone must never authorize that competing history.
      const competing = structuredClone(second);
      const row = competing.spaces[0]!.records.setLogs![0]!;
      row.updatedAt = time + 1;
      const newerFile = previewRestore(await localLookup(), competing.spaces[0], competing.account);
      expect(newerFile.put.some(p => p.kind === 'setLogs')).toBe(true);
      await expect(applyRestore(newerFile)).rejects.toMatchObject({ blocked: expect.any(String) });
      await applyRestore(next, await conflict());
      expect((await plan()).override?.weight).toBe(side === 'local' ? 60 : 80);
      const imported = await db.setLogs.where('setPlanId').equals(ex + ':w4:s2').first();
      expect(imported?.deletedAt).toBe(time);
      await checkLog(db, goal, 60, 5);
      return;
    }
    if (scenario === 'trained siblings stale') {
      expect(next.put.some(p => p.row.id === ex + ':w4:s2')).toBe(false);
      await edit();
      expect((await db.setPlans.get(ex + ':w4:s2'))?.goalWeight).toBe(50);
      await expect(undoable(() => applyRestore(next))).rejects.toThrow(/preview changed/);
      expect(await db.setLogs.where('setPlanId').equals(ex + ':w4:s2').count()).toBe(0);
      expect((await plan()).override).toEqual(older.override);
      next = await again();
      expect(next.put.some(p => p.row.id === ex + ':w4:s2')).toBe(true);
    }
    expect(next.put.some(p => p.kind === 'setPlans' && p.row.id === goal)).toBe(true);
    if (scenario === 'second stale') {
      time += 1000;
      await choose(90);
      await expect(undoable(() => applyRestore(next))).rejects.toThrow(/preview changed/);
      expect((await plan()).override?.weight).toBe(90);
      const fresh = await again();
      expect(fresh.put.some(p => p.kind === 'setPlans' && p.row.id === goal)).toBe(false);
      return;
    }
    if (side) {
      const before = await db.setPlans.toArray();
      for (const perSide of [{ weight: true }, { amount: true }, { weight: false, amount: false }]) {
        const changed = structuredClone(second);
        const exercise = changed.spaces[0]!.records.exercises!.find(e => e.id === ex)!;
        Object.assign(exercise, { perSide, updatedAt: time + 1 });
        const candidate = previewRestore(await localLookup(), changed.spaces[0], changed.account);
        const conflict = await applyRestore(candidate).catch(e => e);
        if (!(conflict instanceof GoalConflict)) throw conflict;
        expect(conflict.groups[0]?.location).toBe(`day 1 (${day.name}) · exercise 1`);
        if (perSide.weight || perSide.amount) {
          expect(conflict.blocked).toMatch(/per-side/);
          await expect(applyRestore(candidate, { review: conflict, sides: [side] })).rejects.toBeInstanceOf(GoalConflict);
        } else expect(conflict.blocked).toBeUndefined();
        expect(await db.setPlans.toArray()).toEqual(before);
      }
      const review = await reviewConflict(undoable(() => applyRestore(next)));
      expect(await db.setPlans.toArray()).toEqual(before);
      expect(await db.setLogs.where('setPlanId').equals(ex + ':w4:s2').count()).toBe(0);
      await expect(applyRestore(next, { ...review, sides: [] })).rejects.toBeInstanceOf(GoalsChanged);
      const log = (await db.setLogs.where('setPlanId').equals(ex + ':w4:s3').first())!;
      await db.setLogs.update(log.id, { actualReps: 6 });
      await expect(applyRestore(next, review)).rejects.toBeInstanceOf(GoalsChanged);
      await db.setLogs.put(log);
      const incoming = second.spaces[0]!.records.setPlans!.find(p => p.id === goal) as SetPlan;
      incoming.override!.weight = 95;
      await expect(applyRestore(next, review)).rejects.toBeInstanceOf(GoalsChanged);
      incoming.override!.weight = 80;
      let checks = 0;
      await expect(undoable(() => applyRestore(next, review, () => {
        if (++checks === 2) throw new Error('account changed');
      }))).rejects.toThrow(/account changed/);
      expect(await db.setPlans.toArray()).toEqual(before);
      expect(await db.setLogs.where('setPlanId').equals(ex + ':w4:s2').count()).toBe(0);
      const action = await undoable(() => applyRestore(next, review));
      await checkDecision(db);
      expect(await applyRestore(await again())).toBe(0);
      time += 1000;
      await logSet(ex + ':w4:s2', { weight: 99, reps: 5 });
      const plans = await db.setPlans.toArray();
      await expect(action.undo()).rejects.toThrow(/training changed/);
      await checkLog(db, ex + ':w4:s2', 99, 5);
      expect(await db.setPlans.toArray()).toEqual(plans);
      return;
    }
    expect(await applyRestore(next)).toBeGreaterThan(0);
    expect((await plan()).override).toEqual(newer.override);
    if (siblings) await checkSiblings(db);
    else expect((await plan()).goalWeight).toBe(50);
    expect(await applyRestore(await again())).toBe(0);
    return;
  }

  if (scenario === 'signed out') await edit();
  const life = spaceLifecycle(db, {
    ...spaces,
    async mySpaces() {
      const response = await spaces.mySpaces();
      expect(await getSetting(SHOWN_SPACE)).toBeUndefined();
      expect(await db.loadingNow()).toBeUndefined();
      if (scenario === 'discovery') await edit();
      return response;
    },
  });
  expect((await life.refresh()).space?.id).toBe(space);
  const pageSize = 8;
  let staged = false;
  const remote: Remote<RecordKind> = {
    async pull(after, limit, kinds) {
      // The next request can start before the preceding page commits.
      if (!staged && after === head) {
        await pageStored(db, after, kinds);
        expect(await db.loadingNow()).toMatchObject({ space, local: [pid] });
        const incoming = (await db.staged.get(['setPlans', goal]))!.data as SetPlan;
        expect(incoming.updatedAt).toBe(newer.updatedAt);
        expect(incoming.override).toEqual(newer.override);
        if (scenario !== 'signed out') expect((await plan()).override).toEqual(older.override);
        if (scenario === 'progression' || scenario === 'reswap') {
          for (const n of sets) {
            const id = scenario === 'progression' ? ex + ':w2:s' + n : replacement + ':w1:s' + n;
            const base = scenario === 'progression' ? 45 : 25;
            expect((await db.staged.get(['setPlans', id]))?.data).toMatchObject({ goalWeight: base });
            expect((await db.setPlans.get(id))?.goalWeight).toBe(base);
          }
        }
        if (scenario !== 'discovery' && scenario !== 'signed out') await edit();
        staged = true;
        time += 1000;
      }
      const page = await real.pull(after, Math.min(limit, pageSize), kinds);
      return page;
    },
    async push(rows) {
      expect(staged).toBe(true);
      expect(await db.loadingNow()).toBeUndefined();
      return real.push(rows);
    },
  };
  if (side) {
    // Dismiss without saving, reopen the database and request a new review.
    await reviewConflict(syncSpace(db, remote, space, { settle }));
    db.close();
    await db.open();
    expect(await revision(space)).toBe(head);
    expect(await db.setLogs.where('setPlanId').equals(ex + ':w4:s2').count()).toBe(0);
    const resolution = await reviewConflict(syncSpace(db, remote, space, { settle }));
    const retry = () => syncSpace(db, remote, space, { settle, resolution });
    await expect(syncSpace(db, remote, space, { settle, resolution, writable: ['setLogs'] }))
      .rejects.toMatchObject({ blocked: expect.stringContaining('owner') });
    const log = (await db.setLogs.where('setPlanId').equals(ex + ':w4:s3').first())!;
    await db.staged.put({ kind: 'setLogs', id: log.id, updated_at: time, rev: head + 1,
      data: { ...log, updatedAt: time, deletedAt: time } });
    await expect(retry()).rejects.toMatchObject({ blocked: expect.stringContaining('safely') });
    await db.staged.delete(['setLogs', log.id]);
    await checkLog(db, ex + ':w4:s3', 50, 5);
    const original = (await db.settings.get(restoredGoalKey(goal)))!;
    await db.settings.delete(original.key);
    await expect(retry()).rejects.toThrow(/changed|conflict/);
    await db.settings.put(original);
    const prior = await plan();
    await db.asSyncRun(() => db.setPlans.update(goal, { goalWeight: 55 }));
    await expect(retry()).rejects.toBeInstanceOf(GoalsChanged);
    await db.asSyncRun(() => db.setPlans.put(prior));
    const row = (await db.staged.get(['setPlans', goal]))!;
    await db.staged.put({ ...row, rev: row.rev + 1 });
    await expect(retry()).rejects.toBeInstanceOf(GoalsChanged);
    await db.staged.put(row);
    const shown = (await db.settings.get(SHOWN_SPACE))!;
    await db.settings.put({ key: shown.key, value: JSON.stringify({ ...JSON.parse(shown.value), generation: 'other' }) });
    await expect(retry()).rejects.toBeInstanceOf(GoalsChanged);
    await db.settings.put(shown);
    await expect(syncSpace(db, remote, space, { resolution, async settle(result) {
      await settle(result);
      throw new Error('injected during resolution');
    } })).rejects.toThrow(/injected during resolution/);
    expect(await plan()).toEqual(prior);
    expect(await db.settings.get(original.key)).toEqual(original);
    expect(await db.loadingNow()).toMatchObject({ space });
    await retry();
    await checkDecision(db);
    await expect(retry()).rejects.toBeInstanceOf(GoalsChanged);
    await syncSpace(db, real, space, { settle });
    await peer.open();
    await syncSpace(peer, real, space);
    await checkDecision(peer);
    expect(await pendingCount(db)).toBe(0);
    return;
  }
  if (scenario === 'trained siblings conflict') {
    await expect(syncSpace(db, remote, space, { settle })).rejects.toThrow(/restored goal conflict/);
    await checkLog(db, ex + ':w4:s3', 50, 5);
    expect((await db.setPlans.get(ex + ':w4:s3'))?.goalWeight).toBe(50);
    expect((await db.staged.get(['setPlans', ex + ':w4:s2']))?.data).toMatchObject({ goalWeight: 45 });
    expect(await revision(space)).toBe(head);
    return;
  }
  if (scenario === 'archived') {
    await expect(syncSpace(db, remote, space, { settle })).rejects.toMatchObject({ blocked: expect.stringContaining('safely') });
    expect((await plan()).override).toEqual(older.override);
    await checkLog(db, goal, 60, 5);
    expect((await db.staged.get(['setPlans', goal]))?.data).toMatchObject({ override: newer.override });
    expect(await revision(space)).toBe(head);
    return;
  }
  if (scenario === 'reopen' || scenario === 'frozen') {
    const attempt = syncSpace(db, remote, space, { async settle(result) {
      await settle(result);
      throw new Error('injected after regeneration');
    } });
    await expect(attempt).rejects.toThrow(scenario === 'frozen' ? /restored goal conflict/ : /injected after regeneration/);
    db.close();
    await db.open();
    expect(await revision(space)).toBe(head);
    expect(await db.settings.get(restoredGoalKey(goal))).toBeDefined();
    expect((await plan()).override).toEqual(older.override);
    expect((await db.staged.get(['setPlans', goal]))?.data).toMatchObject({ override: newer.override });
    expect(await db.loadingNow()).toMatchObject({ space });
    if (scenario === 'frozen') {
      await checkLog(db, goal, 60, 5);
      {
        const conflict = await syncSpace(db, remote, space, { settle }).catch(e => e);
        expect(conflict).toBeInstanceOf(GoalConflict);
        expect(conflict.blocked).toBeUndefined();
        expect(conflict.groups[0].sets).toHaveLength(1);
      }
      time += 1000;
      await choose(60);
    }
  }
  await syncSpace(db, remote, space, { settle });
  expect(await db.settings.where('key').startsWith(RESTORED_GOAL).count()).toBe(0);
  if (scenario === 'undo' || scenario === 'late undo') {
    expect(undo).toBeDefined();
    await expect(undo!()).rejects.toThrow(/goals changed/);
    expect(await db.settings.get(restoredGoalKey(goal))).toBeUndefined();
  }
  expect(staged).toBe(true);
  expect(await db.staged.count()).toBe(0);
  expect(await db.loadingNow()).toBeUndefined();
  expect(await pendingCount(db)).toBe(0);
  const end = await revision(space);
  const first = await plan();
  await checkTraining(db);
  await syncSpace(db, real, space, { settle });
  expect(await revision(space)).toBe(end);
  expect(await plan()).toEqual(first);
  await peer.open();
  // Pull raw SQL winners. regenerate() targets the singleton db, so never run it for peer.
  await syncSpace(peer, real, space);
  expect(await revision(space, peer)).toBe(end);
  expect(await plan(peer)).toEqual(first);
  expect(end).toBeGreaterThanOrEqual(head);

  await checkTraining(peer);
  if (siblings) {
    await checkSiblings(peer);
    await checkSiblings(db);
  }
  if (scenario === 'propagate') {
    expect(first.override).toBeUndefined();
    expect(first.goalWeight).toBe(65);
    return;
  }
  if (scenario === 'reuse') expect(first.createdAt).toBe(newer.createdAt);
  if (scenario === 'server log') await checkLog(peer, goal, 80, 5);
  if (scenario === 'frozen') await checkLog(peer, goal, 60, 5);
  const expected = scenario === 'reaffirm' || scenario === 'frozen' ? older.override :
    manual && scenario !== 'clear' && scenario !== 'late undo' ? newer.override : undefined;
  expect({ override: first.override, effective: effectiveGoal(first).weight }).toEqual({
    override: expected,
    effective: expected?.weight ?? (scenario === 'progression' ? 50 : 45),
  });

  async function checkTraining(d: LiftDB) {
    if (scenario === 'swap' || scenario === 'reswap') await checkSwap(d, true);
    if (scenario === 'progression') await checkProgression(d);
    if (['signed out', 'discovery', 'staged', 'no prior override', 'progression', 'reopen', 'undo', 'undo clear'].includes(scenario)) {
      expect((await plan(d)).goalWeight).toBe(50);
      for (const n of sets) await checkLog(d, ex + ':w1:s' + n, 45, 12);
    }
  }

  async function checkProgression(d: LiftDB) {
    for (const n of sets) {
      const p = (await d.setPlans.get(ex + ':w2:s' + n))!;
      expect(p.deletedAt).toBeUndefined();
      expect(p.override).toBeUndefined();
      expect(p.goalWeight).toBe(50);
    }
    await checkLog(d, ex + ':w2:s1', 50, 9);
  }

  async function checkSwap(d: LiftDB, logged: boolean) {
    expect(await d.exercises.get(replacement)).toMatchObject({ name: 'landmine press', swapOf: ex, activeFromWeek: 1, activeUntilWeek: 1 });
    const plans = await d.setPlans.where('exerciseId').equals(replacement).toArray();
    expect(plans).toHaveLength(3);
    for (const n of sets) {
      expect((await d.setPlans.get(ex + ':w1:s' + n))?.deletedAt).toBeDefined();
      const id = replacement + ':w1:s' + n;
      const p = plans.find(row => row.id === id)!;
      expect(p.deletedAt).toBeUndefined();
      expect(effectiveGoal(p).weight).toBe(35);
      if (logged) await checkLog(d, id, 35, 10);
    }
  }
}

async function checkLog(d: LiftDB, id: string, actualWeight: number, actualReps: number) {
  const logs = await d.setLogs.where('setPlanId').equals(id).filter(l => l.deletedAt === undefined).toArray();
  expect(logs).toEqual([expect.objectContaining({ done: true, actualWeight, actualReps })]);
}

it('numbers repeated exercises after a fully swapped giver like the workout', async () => {
  const day = TEST_TEMPLATE.days[0]!;
  const press = day.exercises!.find(e => e.name === 'overhead press')!;
  const pid = await createFromTemplate({ ...TEST_TEMPLATE, weeks: 4,
    days: [{ ...day, exercises: [{ ...press, name: 'row' }, press] }] }, 'synthetic');
  const original = (await loadProgram(pid))!;
  const giver = original.exercises.find(e => e.name === 'row')!;
  await quickSwap(giver.id, 1, press.name, 35);
  const full = (await loadProgram(pid))!;
  const plans = full.plans.filter(p => p.week === 1 && p.setNumber === 1);
  expect(plans).toHaveLength(2);
  for (const plan of plans) await logSet(plan.id, { weight: 35, reps: 5 });
  const records = { programs: [full.program], days: full.days, exercises: full.exercises, setPlans: full.plans };
  const conflict = await resolveTraining(db, plans, { records: () => records, revision: 1, writable: true }).catch(e => e);
  expect(conflict).toBeInstanceOf(GoalConflict);
  expect(conflict.blocked).toBeUndefined();
  const ordered = full.exercises.filter(e => e.id !== giver.id).sort((a, b) => a.order - b.order);
  for (const [i, ex] of ordered.entries()) {
    expect(conflict.groups).toContainEqual(expect.objectContaining({
      exercise: press.name, location: `day 1 (${day.name}) · exercise ${i + 1}`,
      sets: [expect.objectContaining({ local: expect.objectContaining({ exerciseId: ex.id }) })],
    }));
  }
});
it.each(['discovery', 'staged', 'no prior override'] as const)('manual 80 survives logging (%s)', scenario => run(scenario));
it.each(['trained siblings stale', 'trained siblings sync', 'trained siblings file', 'trained siblings plain', 'trained siblings conflict'] as const)('preserves the entire incoming exercise week: %s', scenario => run(scenario));
it.each(['reuse', 'late undo', 'archived', 'second restore', 'server log', 'second stale'] as const)('review: %s', scenario => run(scenario));
it.each(['reopen', 'undo', 'propagate', 'reaffirm', 'undo clear', 'frozen'] as const)('recovery: %s', scenario => run(scenario));
it.each(['untouched', 'clear', 'progression', 'swap', 'reswap'] as const)('control: %s', scenario => run(scenario));
it.each(resolutions)('review and confirm: %s', scenario => run(scenario));
it.each(['trained siblings file local', 'trained siblings file incoming'] as const)(
  'undo and review the same backup without resurrecting logs: %s', scenario => run(scenario, { undoRestore: true }));

/*
 * The same, by which goals have a time. The server's 80 is the later choice, whatever a backup
 * without times or a newer row suggests, and only setting or clearing it here (before or while
 * signing in) is later still.
 */
const dated = (['server', 'none', 'newer row'] as const).flatMap(times =>
  (['signed out', 'discovery', 'staged', 'untouched', 'no prior override', 'clear', 'reaffirm', 'progression', 'frozen', 'second restore', 'undo clear'] as const)
    .map(scenario => [times, scenario] as const));
it.each(dated)('goal times (%s): %s', (times, scenario) => run(scenario, { times }));
it.each((['none', 'server', 'file'] as const).flatMap(times => resolutions.map(scenario => [times, scenario] as const)))(
  'a decision holds whichever goal has the later time (%s): %s', (times, scenario) => run(scenario, { times }));
it('manual 80 survives logging (signed out)', () => run('signed out'));
