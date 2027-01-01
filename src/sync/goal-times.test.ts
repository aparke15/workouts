import 'fake-indexeddb/auto';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { applyRestore, localLookup, previewRestore } from '../db/backup';
import { db, RESTORED_GOAL, type RecordKind } from '../db/db';
import { clearGoalOverride, loadProgram, logSet, regenerate, setGoalOverride } from '../db/repo';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { undoable, type Undo } from '../db/undo';
import { chosenAt, goalTime, sameGoal } from '../domain/goalMerge';
import { effectiveGoal } from '../domain/goals';
import type { Backup } from '../domain/backup';
import type { GoalOverride, ID, SetPlan } from '../domain/types';
import { phoneSnapshot } from './backup';
import { pendingCount, syncSpace, type SyncResult } from './engine';
import type { Remote } from './replicator';
import { spaceLifecycle } from './spaceLifecycle';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS, forgetGoalTimes } from './testServer';

/*
 * Goals set by hand on one phone while another works its goals out (#109, #111; docs/adr/0012).
 * Every phone runs the app's own code against the real schema. Each test runs with the database as
 * it is now, and as it was before goals had a time: the web app has to work with both.
 */

vi.setConfig({ testTimeout: 30_000 });

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);
afterAll(() => server.pg.close());

/** The time, which the database's clock keeps to, and how far off each phone's clock is. */
let time: number;
let skew: Record<string, number>;
/** PGlite would read the mocked clock of whichever phone is in use. */
const ownClock = () => server.pg.exec(`create or replace function public.now_ms() returns bigint language sql volatile set search_path = '' as $$ select current_setting('test.now')::bigint $$`);
const tick = async (ms: number) => {
  time += ms;
  await server.pg.query(`select set_config('test.now', $1, false)`, [String(time)]);
};

/** Phones that take turns with the app's one database (repo.ts writes no other). The rest wait as they were. */
let holding: string;
let waiting: Map<string, Map<string, unknown[]>>;
async function on<T>(phone: string, fn: () => Promise<T>): Promise<T> {
  if (phone !== holding) {
    await db.syncWrite(async () => {
      const kept = new Map<string, unknown[]>();
      for (const t of db.tables) {
        kept.set(t.name, await t.toArray());
        await t.clear();
        await t.bulkPut((waiting.get(phone)?.get(t.name) ?? []) as object[]);
      }
      waiting.set(holding, kept);
    });
    holding = phone;
    await db.readLoading();
  }
  await tick(1000);
  return fn();
}

let remote: Remote<RecordKind>;
let space: ID;
let ex: ID;
let phones: string[];
let join: () => Promise<unknown>;

const settle = async (r: SyncResult) => {
  expect(r.refused).toBe(0);
  for (const id of r.changedPrograms) await regenerate(id);
};
const sync = (phone: string) => on(phone, () => syncSpace(db, remote, space, { settle }));
const plan = (phone: string, id: ID) => on(phone, async () => (await db.setPlans.get(id))!);
const slot = (week: number, set = 1) => `${ex}:w${week}:s${set}`;
const kg = (weight: number, propagate = false): GoalOverride => ({ weight, reps: 5, propagate });
/** All of a week, well enough to move the goal up. */
const logWeek = async (week: number, weight: number) => {
  for (const s of [1, 2, 3]) await logSet(slot(week, s), { weight, reps: 12 });
};
/** Restores a phone's file into the space on screen, as the account screen does. Returns how many records went in. */
const restore = async (file: Backup) => applyRestore(previewRestore(await localLookup(), file.spaces[0], file.account));

const clean = ({ dirty: _d, ...p }: SetPlan & { dirty?: unknown }) => p as SetPlan;
const plans = (phone: string) => on(phone, async () => (await db.setPlans.orderBy('id').toArray()).map(clean));
const onServer = async (): Promise<SetPlan[]> =>
  (await server.pg.query<{ data: SetPlan }>(`select data from public.records where space_id = $1 and kind = 'setPlans' order by id`, [space])).rows.map((r) => r.data);

/** Every phone syncs in turn until nobody has anything new. Then they all hold what the server does, with goals to match. */
async function everyone(): Promise<SetPlan[]> {
  let last = '';
  for (let pass = 0; ; pass++) {
    expect(pass, 'phones keep changing each other').toBeLessThan(6);
    for (const phone of phones) await sync(phone);
    const rows = JSON.stringify(await onServer());
    if (rows === last) break;
    last = rows;
  }
  const stored = await onServer();
  for (const phone of phones) {
    expect(await plans(phone), phone).toEqual(stored);
    await on(phone, async () => {
      expect(await pendingCount(db)).toBe(0);
      for (const p of await db.programs.toArray()) await regenerate(p.id);
      expect(await pendingCount(db), `${phone} had goals to work out again`).toBe(0);
    });
  }
  return stored;
}

beforeEach(async () => {
  vi.spyOn(Date, 'now').mockImplementation(() => time + (skew[holding] ?? 0));
  [time, holding, waiting, skew, phones] = [Date.UTC(2025, 0, 1), 'gym', new Map(), {}, ['gym', 'home']];
  await db.delete();
  await db.open();
  const user = await server.newUser('individual');
  const life = spaceLifecycle(db, server.spaces(user));
  const personal = await life.personalSpace([]);
  space = personal.id;
  remote = server.remote(user, space);
  join = () => life.switchTo(personal);
  for (const phone of phones) await on(phone, join);
  await sync('gym');
  // One exercise, so finishing its three sets finishes the week.
  const day = TEST_TEMPLATE.days[0]!;
  const press = day.exercises!.find((e) => e.name === 'overhead press')!;
  const program = await on('gym', () => createFromTemplate({ ...TEST_TEMPLATE, weeks: 5, days: [{ ...day, exercises: [press] }] }, 'synthetic'));
  ex = (await loadProgram(program))!.exercises[0]!.id;
  for (const phone of phones) await sync(phone);
});
afterEach(async () => {
  vi.restoreAllMocks();
  await db.delete();
});

describe.each([
  ['the database', false],
  ['a database from before goal times', true],
])('with %s', (_name, before) => {
  beforeAll(async () => {
    await ownClock();
    if (before) await forgetGoalTimes(server.pg);
  });

  it.each([
    ['the phone that logged', ['gym', 'home']],
    ['the phone with the goal', ['home', 'gym']],
  ])('a goal set on one phone survives a week logged offline on another, when %s syncs first', async (_first, order) => {
    await on('home', () => setGoalOverride(slot(2), { weight: 80, reps: 5 }, 'week'));
    await on('gym', () => logWeek(1, 45));
    // The phone at the gym worked its goals out later, so its row is the newer one.
    expect((await plan('gym', slot(2))).updatedAt).toBeGreaterThan((await plan('home', slot(2))).updatedAt);
    for (const phone of order) await sync(phone);
    const stored = (await everyone()).find((p) => p.id === slot(2))!;
    expect(stored).toMatchObject({ override: kg(80), goalWeight: 50 });
    expect(stored.overrideAt).toBeGreaterThan(0);
  });

  it('a goal cleared on one phone stays cleared', async () => {
    await on('home', () => setGoalOverride(slot(2), { weight: 80, reps: 5 }, 'week'));
    await everyone();
    await on('home', () => clearGoalOverride(slot(2)));
    await on('gym', () => logWeek(1, 45));
    expect((await plan('gym', slot(2))).override).toEqual(kg(80));
    for (const phone of ['home', 'gym']) await sync(phone);
    expect((await everyone()).find((p) => p.id === slot(2))).toMatchObject({ goalWeight: 50 });
    expect((await plan('gym', slot(2))).override).toBeUndefined();
  });

  it('works out the weeks after a goal that came from another phone', async () => {
    await on('home', () => setGoalOverride(slot(3), { weight: 70, reps: 5 }, 'future'));
    // Week 5 follows week 2 here, in a newer row: this phone doesn't know about week 3.
    await on('gym', () => setGoalOverride(slot(2), { weight: 80, reps: 5 }, 'future'));
    expect(effectiveGoal(await plan('gym', slot(5))).weight).toBe(80);
    for (const phone of ['gym', 'home']) await sync(phone);
    await everyone();
    for (const phone of phones) {
      const weights = [];
      for (const week of [2, 3, 4, 5]) weights.push(effectiveGoal(await plan(phone, slot(week))).weight);
      expect(weights, phone).toEqual([80, 70, 70, 70]);
    }
  });

  it('two goals for one set: the later choice stays', async () => {
    await on('home', () => setGoalOverride(slot(3), { weight: 80, reps: 5 }, 'week'));
    await on('gym', () => setGoalOverride(slot(3), { weight: 70, reps: 5 }, 'week'));
    await on('home', () => logWeek(1, 45));
    for (const phone of ['gym', 'home']) await sync(phone);
    expect((await everyone()).find((p) => p.id === slot(3))).toMatchObject({ override: kg(70), goalWeight: 50 });
  });

  it('a phone whose clock is behind can still replace a goal it has seen', async () => {
    skew = { home: 1_800_000, gym: -1_800_000 };
    await on('home', () => setGoalOverride(slot(3), { weight: 80, reps: 5 }, 'week'));
    await everyone();
    await on('gym', () => setGoalOverride(slot(3), { weight: 70, reps: 5 }, 'week'));
    await on('home', () => logWeek(1, 45));
    expect((await everyone()).find((p) => p.id === slot(3))).toMatchObject({ override: kg(70), goalWeight: 50 });
    await on('gym', () => clearGoalOverride(slot(3)));
    await everyone();
    expect((await plan('home', slot(3))).override).toBeUndefined();
  });

  it('a phone whose clock is hours ahead syncs, and gives way to a goal set after it', async () => {
    skew = { home: 7_200_000 };
    await on('home', () => setGoalOverride(slot(3), { weight: 80, reps: 5 }, 'week'));
    const first = (await everyone()).find((p) => p.id === slot(3))!;
    expect(first).toMatchObject({ override: kg(80) });
    if (!before) expect(first.overrideAt).toBeLessThanOrEqual(time);
    await on('gym', () => setGoalOverride(slot(3), { weight: 70, reps: 5 }, 'week'));
    expect((await everyone()).find((p) => p.id === slot(3))).toMatchObject({ override: kg(70) });
  });

  it.each([
    ['another phone', 'only reaches this phone after the restore', 80],
    ['another phone', 'is already on this phone', 80],
    ['the file', 'only reaches this phone after the restore', 60],
  ])('restoring a backup while signed in: the later goal is from %s, and the server’s %s', async (later, when, weight) => {
    phones = ['gym', 'home', 'tablet'];
    await on('tablet', join);
    await sync('tablet');
    const set = (phone: string, w: number) => on(phone, () => setGoalOverride(slot(3), { weight: w, reps: 5 }, 'week'));
    if (later === 'the file') await set('gym', 80);
    await set('home', 60);
    const file = await on('home', () => phoneSnapshot(db));
    // Only the file is left of that phone.
    phones = ['gym', 'tablet'];
    if (later !== 'the file') await set('gym', 80);
    await sync('gym');
    if (when.startsWith('is already')) await sync('tablet');
    // The restore and the logged week make this phone's rows the newest of all.
    expect(await on('tablet', () => restore(file))).toBe(when.startsWith('is already') ? 0 : 1);
    await on('tablet', () => logWeek(1, 45));
    await sync('tablet');
    expect((await everyone()).find((p) => p.id === slot(3))).toMatchObject({ override: kg(weight), goalWeight: 50 });
    for (const phone of phones) expect(effectiveGoal(await plan(phone, slot(3))).weight, phone).toBe(weight);
  });

  it('a second backup restored while signed in brings its later goal, without asking, into a week trained here too', async () => {
    await on('home', () => setGoalOverride(slot(3), { weight: 60, reps: 5 }, 'week'));
    const first = await on('home', () => phoneSnapshot(db));
    await on('home', () => setGoalOverride(slot(3), { weight: 80, reps: 5 }, 'week'));
    await on('home', () => logSet(slot(3, 2), { weight: 45, reps: 5 }));
    const second = await on('home', () => phoneSnapshot(db));
    phones = ['gym'];
    await on('gym', async () => {
      await restore(first);
      await logWeek(1, 45);
      await logSet(slot(3, 3), { weight: 50, reps: 5 });
      await restore(second);
      expect(await db.setPlans.get(slot(3))).toMatchObject({ override: kg(80), goalWeight: 50 });
      // Those notes are for a phone that signs in later, which then asks.
      expect(await db.settings.where('key').startsWith(RESTORED_GOAL).count()).toBe(0);
    });
    expect((await everyone()).find((p) => p.id === slot(3))).toMatchObject({ override: kg(80), goalWeight: 50 });
  });

  it('undoing a goal reaches the phones that have it', async () => {
    const { undo } = await on('home', () => undoable(() => setGoalOverride(slot(3), { weight: 80, reps: 5 }, 'week')));
    await everyone();
    expect((await plan('gym', slot(3))).override).toEqual(kg(80));
    await on('home', () => undo());
    await on('gym', () => logWeek(1, 45));
    await everyone();
    for (const phone of phones) expect((await plan(phone, slot(3))).override, phone).toBeUndefined();
  });

  it('a goal changed in an app from before goal times still reaches the others', async () => {
    await on('home', () => setGoalOverride(slot(3), { weight: 80, reps: 5 }, 'week'));
    await everyone();
    // What that app did: the time it found stays, since it writes only the fields it knows.
    await on('gym', () => db.setPlans.update(slot(3), { override: kg(90), updatedAt: Date.now() }));
    await sync('gym');
    // A database that merges gives the change a time, so a phone that hasn't seen it can't undo it by
    // logging. An older one can't tell which of the two changed, and the newer row wins, as it used to.
    if (!before) await on('home', () => logWeek(1, 45));
    expect((await everyone()).find((p) => p.id === slot(3))).toMatchObject({ override: kg(90) });
    await on('gym', () => db.setPlans.update(slot(3), { override: undefined, updatedAt: Date.now() }));
    await everyone();
    for (const phone of phones) expect((await plan(phone, slot(3))).override, phone).toBeUndefined();
  });

  // For a longer run: GOAL_SEEDS=200, and GOAL_SEED_FROM to split one up.
  const from = Number(process.env['GOAL_SEED_FROM'] ?? 1);
  it.each(Array.from({ length: Number(process.env['GOAL_SEEDS'] ?? 3) }, (_, i) => from + i))('three phones in any order keep every last choice (run %i)', async (seed) => {
    let state = seed * 7919;
    const pick = (n: number) => Math.floor(((state = (state * 1103515245 + 12345) % 2147483648) / 2147483648) * n);
    skew = { gym: 0, home: -600_001, tablet: 1_800_003 };
    phones = ['gym', 'home', 'tablet'];
    await on('tablet', join);
    await sync('tablet');

    /** The last choice for each set. Two, if both phones replaced the same goal dated ahead: then either may stay. */
    const chosen = new Map<ID, { at: number; goals: SetPlan[] }>();
    const undos = new Map<string, Undo>();
    const files: Backup[] = [];
    /** Runs a goal change and notes every goal it chose or cleared. */
    const choose = async (action: () => Promise<unknown>) => {
      const was = new Map((await db.setPlans.toArray()).map((p) => [p.id, p]));
      await action();
      for (const p of await db.setPlans.toArray()) {
        if (goalTime(p) === goalTime(was.get(p.id))) {
          expect(sameGoal(p, was.get(p.id)), 'a goal changed without a time').toBe(true);
          continue;
        }
        expect(p.overrideAt).toBeGreaterThanOrEqual(chosenAt(0, was.get(p.id)));
        const last = chosen.get(p.id);
        if (!last || last.at < p.overrideAt!) chosen.set(p.id, { at: p.overrideAt!, goals: [p] });
        else if (last.at === p.overrideAt) last.goals.push(p);
      }
    };
    for (let step = 0; step < 24; step++) {
      const phone = phones[pick(3)]!;
      const id = slot(1 + pick(5), 1 + pick(3));
      await on(phone, async () => {
        const logs = async () => new Set((await db.setLogs.toArray()).filter((l) => !l.deletedAt).map((l) => l.setPlanId));
        switch (pick(9)) {
          case 0:
          case 1:
            return choose(async () => undos.set(phone, (await undoable(() => setGoalOverride(id, { weight: 40 + 5 * pick(12), reps: 5 }, pick(2) ? 'week' : 'future'))).undo));
          case 2:
            return choose(() => clearGoalOverride(id));
          case 3:
            // Refused when the goals have changed since, which is fine.
            return choose(async () => undos.get(phone)?.().catch(() => undefined));
          case 4: {
            const done = await logs();
            const next = (await db.setPlans.orderBy('id').toArray()).find((p) => !p.deletedAt && !done.has(p.id));
            return next && logSet(next.id, { weight: 45 + 5 * pick(4), reps: 12 });
          }
          case 5:
            return files.push(await phoneSnapshot(db));
          case 6:
            return files.length && restore(files[pick(files.length)]!);
          default:
            return syncSpace(db, remote, space, { settle });
        }
      });
    }
    const stored = new Map((await everyone()).map((p) => [p.id, p]));
    expect(chosen.size).toBeGreaterThan(0);
    for (const [id, { at, goals }] of chosen) {
      const p = stored.get(id)!;
      expect(goals.some((g) => sameGoal(g, p)), `${id} ends with ${JSON.stringify(p.override)}, not ${JSON.stringify(goals.map((g) => g.override))}`).toBe(true);
      if (!before) expect(goalTime(p)).toBeGreaterThanOrEqual(at);
    }
  });
});
