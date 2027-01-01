import 'fake-indexeddb/auto';
import Dexie from 'dexie';
import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { ACTIVE_PROGRAM, LiftDB, RECORD_KINDS, RESTORED_GOAL, SHOWN_SPACE, SPACE_LOADING, SpaceLoadingError, db, getSetting, setSetting, withoutSyncMark, type RecordKind } from '../db/db';
import { exportProgram } from '../db/io';
import { logSet, regenerate, setGoalOverride } from '../db/repo';
import { LAST_EXPORT, lastExportAt, setLastExportAt } from '../db/backup';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { currentSession, startWorkout, storedSession } from '../db/workout';
import type { BaseRecord, BodyEntry, ID, Program, SetPlan } from '../domain/types';
import { syncAccount } from './account';
import { pendingCount, spaceRecordSet, syncSpace, type SyncResult } from './engine';
import { phoneSnapshot } from './backup';
import { withFirstPage, type Remote } from './replicator';
import { sendKept, settingScope, spaceLifecycle, storedSpace, type SpaceLifecycle } from './spaceLifecycle';
import { AccountChanged, spaceList } from './spaceList';
import type { Departure, SpaceServer } from './spaceServer';
import { LAST_SYNCED, type SpaceInfo } from './status';
import { TestServer, pageStored } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * The space lifecycle on one phone (the app's own database, on fake-indexeddb) against the real
 * schema in PGlite. Each test makes its own accounts and spaces.
 */

// Passed through, unless a test makes it do more.
vi.mock('./engine', async (original) => {
  const engine = await original<typeof import('./engine')>();
  return { ...engine, pendingCount: vi.fn(engine.pendingCount) };
});

// Each test builds accounts, spaces and programs on the real schema: slower than most on a busy machine.
vi.setConfig({ testTimeout: 30_000 });

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);
beforeEach(async () => {
  await db.delete();
  await db.open();
});

const entry = (date: string): BodyEntry => ({ id: `w-${date}`, date, weight: 180, unit: 'lb', createdAt: 1, updatedAt: 1 });

/** This phone, signed in as `user`. */
function phone(user: ID): SpaceLifecycle & { sync(): Promise<void> } {
  const life = spaceLifecycle(db, server.spaces(user));
  return Object.assign(life, {
    /** What the runner does: settle the space, then sync account and space records. */
    async sync() {
      const { space } = await life.refresh();
      await syncAccount(db, server.accountRemote(user), user);
      if (space) await syncSpace(db, server.remote(user, space.id), space.id);
    },
  });
}

/** A trainer with a personal space and a client space, both with a program in them. */
async function trainerWithTwoSpaces() {
  const trainer = await server.newUser('trainer');
  const p = phone(trainer);
  const personal = await p.personalSpace([]);
  const client = await p.createClientSpace('alex');
  for (const space of [personal, client]) {
    await p.switchTo(space);
    await p.sync();
    await createFromTemplate(TEST_TEMPLATE, `program in ${space.name}`);
    await p.sync();
  }
  return { trainer, p, personal, client };
}

const programNames = async () => (await db.programs.toArray()).map((x) => x.name);
const settingKeys = async () => (await db.settings.toCollection().primaryKeys()).sort();

describe('space lifecycle', () => {
  it('enters the space a client is trained in, with nothing on the phone yet', async () => {
    const { inviteCode } = await server.newSpace();
    const client = await server.newClient(inviteCode);
    const p = phone(client);
    const { space } = await p.refresh();
    expect(space).toMatchObject({ role: 'client', personal: false });
    expect((await p.shown())?.id).toBe(space?.id);
  });

  it('puts programs made before signing in into a new personal space', async () => {
    const user = await server.newUser('individual');
    await createFromTemplate(TEST_TEMPLATE, 'mine');
    const p = phone(user);
    const { space } = await p.refresh();
    expect(space).toMatchObject({ personal: true, role: 'trainer' });
    expect(await pendingCount(db)).toBeGreaterThan(0);
  });

  it('switch: the space records and space settings go; account records and settings stay', async () => {
    const { trainer, p, personal, client } = await trainerWithTwoSpaces();
    // The phone shows the client space now; add account-wide things.
    await db.bodyEntries.add(entry('2026-12-01'));
    await p.learnAccountType();
    await setSetting('library.fetchedAt', '1');
    await setSetting(ACTIVE_PROGRAM, 'old');
    await p.sync();
    expect(await programNames()).toEqual(['program in alex']);

    await p.switchTo(personal);
    expect((await p.shown())?.id).toBe(personal.id);
    expect(await db.programs.count()).toBe(0);
    expect(await db.bodyEntries.count()).toBe(1);
    const keys = await settingKeys();
    expect(keys).toContain(`sync.account:${trainer}`);
    expect(keys).toContain('account.type');
    expect(keys).toContain('library.fetchedAt');
    expect(keys).not.toContain(`sync.cursor:${client.id}`);
    expect(keys).not.toContain(ACTIVE_PROGRAM);

    await p.sync();
    expect(await programNames()).toEqual(['program in my programs']);
  });

  it("won't switch with changes that haven't synced", async () => {
    const { p, personal } = await trainerWithTwoSpaces();
    await createFromTemplate(TEST_TEMPLATE, 'not synced');
    await expect(p.switchTo(personal)).rejects.toThrow(/haven't synced/);
    expect(await programNames()).toContain('not synced');
  });

  it('an edit made just after the switch counts what waits is never cleared unpushed: the switch is refused, or the edit comes after the clear', async () => {
    const { p, personal, client } = await trainerWithTwoSpaces();
    const id = (await db.programs.toArray())[0]!.id;
    let edit: Promise<number> | undefined;
    const counted = (await vi.importActual<typeof import('./engine')>('./engine')).pendingCount;
    vi.mocked(pendingCount).mockImplementationOnce(async (d) => {
      const n = await counted(d);
      // The person renames the program right then, in a transaction of its own.
      edit = Dexie.ignoreTransaction(() => db.programs.update(id, { name: 'renamed meanwhile', updatedAt: Date.now() }));
      edit.catch(() => undefined);
      return n;
    });
    const switched = await p.switchTo(personal).then(
      () => true,
      () => false,
    );
    expect(edit).toBeDefined();
    // Saved means it changed the program; after the switch there's none here to change.
    const saved = await edit!.then(
      (n) => n === 1,
      (e: unknown) => {
        if (e instanceof SpaceLoadingError) return false;
        throw e;
      },
    );
    if (saved) {
      // It went through, so it must still be here, waiting to go up, with the client's space shown.
      expect(switched).toBe(false);
      expect((await storedSpace(db))?.id).toBe(client.id);
      expect((await db.programs.get(id))?.name).toBe('renamed meanwhile');
      expect(await pendingCount(db)).toBe(1);
    } else expect(switched).toBe(true);
  });

  it("leave: the client's phone drops the trainer's space, the server drops the client", async () => {
    const { space, inviteCode } = await server.newSpace();
    const client = await server.newClient(inviteCode);
    const p = phone(client);
    await p.sync();
    await db.bodyEntries.add(entry('2026-12-02'));
    await p.sync();

    await p.leave();
    expect(await p.shown()).toBeUndefined();
    expect(await db.programs.count()).toBe(0);
    expect(await db.bodyEntries.count()).toBe(1);
    expect(await settingKeys()).toEqual([`sync.account:${client}`]);
    expect((await server.spaces(client).mySpaces()).map((s) => s.id)).not.toContain(space);
  });

  it("won't leave with changes that haven't synced: the client stays in the space and they still go up", async () => {
    const { space, inviteCode } = await server.newSpace();
    const client = await server.newClient(inviteCode);
    const p = phone(client);
    await p.sync();
    await db.setLogs.add({ id: 'l1', programId: 'p1', exerciseId: 'e1', setPlanId: 's1', week: 1, date: 1, actualReps: 5, done: true, createdAt: 1, updatedAt: 1 });
    await expect(p.leave()).rejects.toThrow(/haven't synced yet/);
    expect((await server.spaces(client).mySpaces()).map((s) => s.id)).toContain(space);
    await p.sync();
    expect((await server.remote(client, space).pull(0, 10, ['setLogs'])).map((r) => r.id)).toEqual(['l1']);
    await p.leave();
    expect(await p.shown()).toBeUndefined();
  });

  it("removed: the client's phone drops the space on its next refresh", async () => {
    const { space, trainer, inviteCode } = await server.newSpace();
    await server.ownerWrite(space, { kind: 'programs', id: 'p1', data: { id: 'p1', name: 'block', weeks: 4, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 }, updated_at: 1 });
    const client = await server.newClient(inviteCode);
    const p = phone(client);
    await p.sync();
    expect(await programNames()).toEqual(['block']);

    await server.spaces(trainer).removeClient(space);
    const after = await p.refresh();
    expect(after.space).toBeUndefined();
    expect(await p.shown()).toBeUndefined();
    expect(await db.programs.count()).toBe(0);
    expect((await settingKeys()).filter((k) => k.startsWith('sync.cursor:'))).toEqual([]);
  });

  it("trainer removing the client keeps the space and its program on the trainer's phone", async () => {
    const { p, client } = await trainerWithTwoSpaces();
    await server.newClient(client.inviteCode!);
    await p.removeClient();
    expect((await p.shown())?.id).toBe(client.id);
    expect(await programNames()).toEqual(['program in alex']);
  });

  it('delete: the trainer deletes the client space; the phone drops it and enters the personal space next', async () => {
    const { p, personal, client } = await trainerWithTwoSpaces();
    await p.deleteShown();
    expect(await p.shown()).toBeUndefined();
    expect(await db.programs.count()).toBe(0);
    const { space, spaces } = await p.refresh();
    expect(spaces.map((s) => s.id)).not.toContain(client.id);
    expect(space?.id).toBe(personal.id);
  });

  it('forget: every record and every setting goes', async () => {
    const { p } = await trainerWithTwoSpaces();
    await db.bodyEntries.add(entry('2026-12-03'));
    await p.learnAccountType();
    await p.sync();
    await p.forget();
    expect(await p.shown()).toBeUndefined();
    expect(await p.accountType()).toBeUndefined();
    for (const t of db.tables) expect(await t.count()).toBe(0);
  });

  it("forget: this phone's backup settings stay; the account's last sync goes", async () => {
    const { p } = await trainerWithTwoSpaces();
    await setSetting(LAST_SYNCED, '5');
    await setLastExportAt(7);
    await p.forget();
    expect(await settingKeys()).toEqual([LAST_EXPORT]);
    expect(await lastExportAt()).toBe(7);
  });

  it('knows what every setting the phone writes goes with', async () => {
    const { p, trainer } = await trainerWithTwoSpaces();
    const full = await db.programs.toCollection().first();
    await startWorkout(full!.id, 'd', 1);
    await p.claim(trainer);
    await p.learnAccountType();
    await setSetting('library.shared', '[]');
    await setSetting('library.outbox', '[]');
    await setSetting('seeded', '1');
    await setSetting(ACTIVE_PROGRAM, 'x');
    await setSetting(LAST_SYNCED, '1');
    await setLastExportAt(1);
    await db.bodyEntries.add({ ...entry('2026-12-04'), note: 'x'.repeat(10_001) } as never);
    await p.sync();
    await db.programs.put({ ...full!, name: 'x'.repeat(100_000), updatedAt: Date.now() });
    await p.sync();
    expect((await settingKeys()).some((k) => k.startsWith('sync.refused'))).toBe(true);
    for (const key of await settingKeys()) expect([key, settingScope(key)]).not.toEqual([key, undefined]);
    expect(settingScope('sync.space')).toBe('space');
    expect(settingScope(SPACE_LOADING)).toBe('space');
    expect(settingScope('workout.current')).toBe('phone');
    expect(settingScope('sync.refused.account:u')).toBe('account');
    expect(settingScope(LAST_SYNCED)).toBe('account');
    expect(settingScope(LAST_EXPORT)).toBe('phone');
    expect(settingScope('account.kept:u')).toBe('phone');
  });
});

describe("changes that hadn't synced when another account signs in", () => {
  /** This phone as `user` signs in on it: what a sync run does. `offline` spaces can't be sent to. */
  async function signIn(user: ID, offline: ID[] = []) {
    const p = phone(user);
    await p.claim(user);
    const { spaces } = await p.refresh();
    const remote = (space: ID): Remote<RecordKind> =>
      offline.includes(space) ? { push: () => Promise.reject(new TypeError('Failed to fetch')), pull: () => Promise.reject(new TypeError('Failed to fetch')) } : server.remote(user, space);
    await sendKept(db, user, spaces, remote, () => {});
    await p.sync();
    return p;
  }
  /** Logs the shown program's first set at `reps`, unsent. */
  async function log(reps: number) {
    const plan = (await db.setPlans.filter((s) => s.setNumber === 1 && s.week === 1).first())!;
    await logSet(plan.id, { weight: 65, reps });
  }
  /** Reps of every set the server has for a space. */
  const logged = async (user: ID, space: ID) =>
    (await server.remote(user, space).pull(0, 1000, ['setLogs'])).map((r) => (r.data as { actualReps?: number }).actualReps);
  const kept = async () => (await settingKeys()).filter((k) => k.startsWith('account.kept:'));

  it('a set goes to its own space once its account is back, though the other signed out and another space shows', async () => {
    const { trainer, client } = await trainerWithTwoSpaces();
    await signIn(trainer); // the client's space shows
    await log(9);
    const other = await server.newUser('individual');
    const o = await signIn(other);
    expect(await o.shown()).toBeUndefined();
    for (const t of [db.programs, db.setLogs, db.setPlans]) expect(await t.count()).toBe(0);
    expect(await logged(trainer, client.id)).toEqual([]);
    await o.forget();
    const p = await signIn(trainer);
    expect((await p.shown())?.personal).toBe(true);
    expect(await logged(trainer, client.id)).toEqual([9]);
    expect(await kept()).toEqual([]);
  });

  it("a trainer's edits aren't dropped by their client signing in on the same phone", async () => {
    const { trainer, client } = await trainerWithTwoSpaces();
    await signIn(trainer);
    const program = (await db.programs.toCollection().first())!;
    await db.programs.put({ ...program, name: 'renamed', updatedAt: Date.now() + 1 });
    const alex = await server.newUser('individual');
    const c = await signIn(alex);
    await c.switchTo(await c.joinTrainer(client.inviteCode!));
    await c.sync();
    expect(await programNames()).toEqual(['program in alex']);
    await signIn(trainer);
    const names = (await server.remote(trainer, client.id).pull(0, 1000, ['programs'])).map((r) => (r.data as Program).name);
    expect(names).toEqual(['renamed']);
  });

  it('a set that still cannot be sent waits for the next sync, with any logged since', async () => {
    const { trainer, client } = await trainerWithTwoSpaces();
    await signIn(trainer);
    await log(9);
    const other = await server.newUser('individual');
    await signIn(other);
    const p = await signIn(trainer, [client.id]);
    expect(await kept()).toEqual([`account.kept:${trainer}`]);
    // Back in that space, the same set is corrected; then the other account signs in again.
    await p.switchTo(client);
    await p.sync();
    await log(11);
    await signIn(other);
    await signIn(trainer);
    expect((await logged(trainer, client.id)).sort()).toEqual([11, 9].sort());
    expect(await kept()).toEqual([]);
  });

  it.each([false, true])('a late recovery receipt keeps a newer set (original owner back: %s)', async (back) => {
    const { trainer, client } = await trainerWithTwoSpaces();
    await signIn(trainer);
    await log(9);
    const other = await server.newUser('individual');
    await signIn(other);
    const p = await signIn(trainer, [client.id]);
    await p.switchTo(client);
    await p.sync();
    expect(await logged(trainer, client.id)).toEqual([]);
    const next = await db.setPlans.filter(s => s.week === 1 && s.setNumber === 2).first();
    expect(next).toBeDefined();

    // No browser lock. The first send succeeds but its reply is delayed.
    // A second tab logs another set and the phone changes accounts again.
    let active = trainer;
    let changed = false;
    const held = (space: ID): Remote<RecordKind> => {
      const transport = server.remote(trainer, space);
      return {
        pull: (...args) => transport.pull(...args),
        async push(batch) {
          const reply = await transport.push(batch);
          await logSet(next!.id, { weight: 65, reps: 11 });
          await signIn(other);
          active = other;
          // Both transitions can finish before this tab notices either one.
          if (back) {
            await phone(trainer).claim(trainer);
            active = trainer;
          }
          changed = true;
          return reply;
        },
      };
    };
    try {
      await sendKept(db, trainer, [client], held, () => {
        if (active !== trainer) throw new AccountChanged();
      });
    } catch (e) {
      if (!(e instanceof AccountChanged)) throw e;
    }
    expect(changed).toBe(true);
    expect(await db.setLogs.count()).toBe(0);
    expect(await logged(trainer, client.id)).toEqual([9]);
    await signIn(trainer);
    expect((await logged(trainer, client.id)).sort((a, b) => a! - b!)).toEqual([9, 11]);
    expect(await kept()).toEqual([]);
  });

  it("programs that weren't in a space yet, and their restored goals, come back to their own account", async () => {
    const maker = await server.newUser('individual');
    const p = phone(maker);
    await p.claim(maker);
    await createFromTemplate(TEST_TEMPLATE, 'mine');
    const plan = (await db.setPlans.toCollection().first())!;
    await setSetting(RESTORED_GOAL + plan.id, '{}');
    const count = await db.setPlans.count();
    const other = await server.newUser('individual');
    const o = await signIn(other);
    expect(await o.shown()).toBeUndefined();
    expect(await programNames()).toEqual([]);
    expect(await getSetting(RESTORED_GOAL + plan.id)).toBeUndefined();
    await phone(maker).claim(maker);
    expect(await programNames()).toEqual(['mine']);
    expect(await db.setPlans.where('dirty').equals(1).count()).toBe(count);
    expect(await getSetting(RESTORED_GOAL + plan.id)).toBe('{}');
    await db.settings.delete(RESTORED_GOAL + plan.id);
    const back = await signIn(maker);
    const home = (await back.shown())!;
    expect(home.personal).toBe(true);
    expect(await server.remote(maker, home.id).pull(0, 1000, ['programs'])).toHaveLength(1);
  });

  /** The first set of week 3, which logging week 1 doesn't lock. */
  const weekThree = async () => (await db.setPlans.filter((p) => p.week === 3 && p.setNumber === 1).first())!;

  it('a goal set by hand that still cannot be sent stays when its set plan is worked out again', async () => {
    const { trainer, client } = await trainerWithTwoSpaces();
    await signIn(trainer);
    const { id } = await weekThree();
    await setGoalOverride(id, { weight: 80, reps: 5 }, 'week');
    const other = await server.newUser('individual');
    await signIn(other);
    const p = await signIn(trainer, [client.id]);
    await p.switchTo(client);
    await p.sync();
    // The set plan here is the server's, without that goal. Working its goals out makes it the newer one.
    const plan = (await db.setPlans.get(id))!;
    expect(plan.override).toBeUndefined();
    await db.setPlans.put({ ...plan, goalWeight: 50, updatedAt: Date.now() + 1000 });
    await signIn(other);
    await signIn(trainer);
    const sent = (await server.remote(trainer, client.id).pull(0, 1000, ['setPlans'])).find((r) => r.id === id)!.data as SetPlan;
    expect(sent).toMatchObject({ goalWeight: 50, override: { weight: 80, reps: 5 } });
    expect(await kept()).toEqual([]);
  });

  it('a goal set by hand that was set aside stays when an older copy of its program was restored meanwhile', async () => {
    const maker = await server.newUser('individual');
    await phone(maker).claim(maker);
    await createFromTemplate(TEST_TEMPLATE, 'mine');
    const copy = new Map<RecordKind, BaseRecord[]>();
    for (const kind of RECORD_KINDS) copy.set(kind, await db.recordTable(kind).toArray());
    const { id } = await weekThree();
    await setGoalOverride(id, { weight: 80, reps: 5 }, 'week');
    await (await signIn(await server.newUser('individual'))).forget();
    for (const [kind, rows] of copy) await db.recordTable(kind).bulkPut(rows.map((r) => ({ ...r, updatedAt: Date.now() + 1000 })));
    await phone(maker).claim(maker);
    expect(await db.setPlans.get(id)).toMatchObject({ override: { weight: 80, reps: 5 }, dirty: 1 });
  });

  it("goes if its account is no longer in the space, and with an account that's deleted", async () => {
    const { trainer, p: before, client } = await trainerWithTwoSpaces();
    await signIn(trainer);
    await log(9);
    const other = await server.newUser('individual');
    await signIn(other);
    await server.spaces(trainer).deleteSpace(client.id);
    const p = await signIn(trainer);
    expect(await kept()).toEqual([]);
    await p.sync();
    await log(10);
    await signIn(other);
    expect(await kept()).toEqual([`account.kept:${trainer}`]);
    await before.forget(other);
    expect(await kept()).toEqual([`account.kept:${trainer}`]);
    await before.forget(trainer);
    expect(await kept()).toEqual([]);
  });

  it("leaves records alone when their space can't be told", async () => {
    const { trainer } = await trainerWithTwoSpaces();
    await signIn(trainer);
    await log(9);
    await setSetting(SHOWN_SPACE, '{');
    const other = await server.newUser('individual');
    await phone(other).claim(other);
    expect(await db.setLogs.count()).toBe(1);
    expect(await getSetting(SHOWN_SPACE)).toBe('{');
    await expect(phone(other).refresh()).rejects.toThrow("can't identify the space");
  });
});

describe('leaving and deleting, asked again after a lost answer', () => {
  /** `user`'s server, noting what it's asked; `lose` drops the answer to that many departures, and `old` is one without depart_space. */
  function wire(user: ID, { lose = 0, old = false } = {}) {
    const real = server.spaces(user);
    const asked: Departure[] = [];
    const legacy: string[] = [];
    const seam: SpaceServer = {
      ...real,
      mySpaces: async () => (await real.mySpaces()).map((s) => (old ? { ...s, membership: undefined } : s)),
      async departSpace(d) {
        asked.push(d);
        const accepted = await real.departSpace(d);
        if (lose-- > 0) throw new TypeError('Failed to fetch');
        return accepted;
      },
      leaveSpace: async (id) => (legacy.push(`leave ${id}`), real.leaveSpace(id)),
      deleteSpace: async (id) => (legacy.push(`delete ${id}`), real.deleteSpace(id)),
    };
    return { life: spaceLifecycle(db, seam), asked, legacy };
  }

  it('a leave tried again is the same request, and the phone then drops the space', async () => {
    const { space, trainer, inviteCode } = await server.newSpace();
    const client = await server.newClient(inviteCode);
    const { life, asked, legacy } = wire(client, { lose: 1 });
    await life.refresh();
    await expect(life.leave()).rejects.toThrow(/Failed to fetch/);
    expect((await life.shown())?.id).toBe(space);
    const code = (await server.spaces(trainer).mySpaces())[0]!.inviteCode;
    // Closed and opened again meanwhile: the request is on the phone, not in memory.
    const reopened = wire(client);
    await reopened.life.leave();
    expect(reopened.asked).toEqual(asked);
    expect(legacy).toEqual([]);
    expect(await life.shown()).toBeUndefined();
    expect((await server.spaces(trainer).mySpaces())[0]).toMatchObject({ inviteCode: code, members: 1 });
    expect(await settingKeys()).not.toContain('sync.departure');
  });

  it("a leave confirmed for a stay that ended never ends the next one", async () => {
    const { space, trainer, inviteCode } = await server.newSpace();
    const client = await server.newClient(inviteCode);
    const { life, asked } = wire(client);
    await life.refresh();
    // Removed, and back with a new code, on another device.
    const { inviteCode: fresh } = await server.spaces(trainer).removeClient(space);
    await server.spaces(client).joinSpace(fresh!);
    await expect(life.leave()).rejects.toThrow(/nothing was done/);
    expect(await server.spaces(client).mySpaces()).toHaveLength(1);
    expect(await settingKeys()).not.toContain('sync.departure');
    await life.refresh();
    await life.leave();
    expect(new Set(asked.map((a) => a.operation)).size).toBe(2);
    expect(await server.spaces(client).mySpaces()).toEqual([]);
  });

  it('a deleted space goes for both, and a client whose set never synced loses it with the space', async () => {
    const { space, trainer, inviteCode } = await server.newSpace();
    const client = await server.newClient(inviteCode);
    const t = wire(trainer, { lose: 1 });
    await t.life.refresh();
    await expect(t.life.deleteShown()).rejects.toThrow(/Failed to fetch/);
    await t.life.deleteShown();
    expect(t.asked).toEqual([t.asked[0], t.asked[0]]);
    expect(await t.life.shown()).toBeUndefined();
    expect(await server.spaces(client).mySpaces()).toEqual([]);
    await expect(server.remote(client, space).push([])).rejects.toThrow(/not a member/);
  });

  it('a server without depart_space is asked the way it knows', async () => {
    const { space, trainer, inviteCode } = await server.newSpace();
    const client = await server.newClient(inviteCode);
    const c = wire(client, { old: true });
    await c.life.refresh();
    await c.life.leave();
    const t = wire(trainer, { old: true });
    await t.life.refresh();
    await t.life.deleteShown();
    expect([...c.asked, ...t.asked]).toEqual([]);
    expect([...c.legacy, ...t.legacy]).toEqual([`leave ${space}`, `delete ${space}`]);
    expect(await server.spaces(trainer).mySpaces()).toEqual([]);
  });
});

describe('the workout in progress', () => {
  async function startIn(space: SpaceInfo) {
    const program = (await db.programs.toArray())[0]!;
    const day = (await db.days.where('programId').equals(program.id).first())!;
    await startWorkout(program.id, day.id, 1, 5_000);
    expect((await currentSession())?.spaceId).toBe(space.id);
  }

  it('is kept through a switch, hidden while another space shows, and still running on switching back', async () => {
    const { p, personal, client } = await trainerWithTwoSpaces();
    await startIn(client);
    await p.switchTo(personal);
    await p.sync();
    expect(await currentSession()).toBeUndefined();
    expect((await storedSession())?.spaceId).toBe(client.id);
    await p.switchTo(client);
    await p.sync();
    expect(await currentSession()).toMatchObject({ startedAt: 5_000, spaceId: client.id });
  });

  it('is cleared when the client leaves its space', async () => {
    const { space, inviteCode } = await server.newSpace();
    await server.ownerWrite(space, { kind: 'programs', id: 'p1', data: { id: 'p1', name: 'block', weeks: 4, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 }, updated_at: 1 });
    await server.ownerWrite(space, { kind: 'days', id: 'd1', data: { id: 'd1', programId: 'p1', name: 'a', order: 0, type: 'strength', createdAt: 1, updatedAt: 1 }, updated_at: 1 });
    const client = await server.newClient(inviteCode);
    const p = phone(client);
    await p.sync();
    await startIn((await p.shown())!);
    await p.leave();
    expect(await storedSession()).toBeUndefined();
  });

  it('is cleared when its space is deleted, even while another space shows', async () => {
    const { trainer, p, personal, client } = await trainerWithTwoSpaces();
    await startIn(client);
    await p.switchTo(personal);
    await server.spaces(trainer).deleteSpace(client.id);
    await p.refresh();
    expect(await storedSession()).toBeUndefined();
  });

  it('is cleared when the phone is removed from its space', async () => {
    const { space, trainer, inviteCode } = await server.newSpace();
    await server.ownerWrite(space, { kind: 'programs', id: 'p1', data: { id: 'p1', name: 'block', weeks: 4, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 }, updated_at: 1 });
    await server.ownerWrite(space, { kind: 'days', id: 'd1', data: { id: 'd1', programId: 'p1', name: 'a', order: 0, type: 'strength', createdAt: 1, updatedAt: 1 }, updated_at: 1 });
    const client = await server.newClient(inviteCode);
    const p = phone(client);
    await p.sync();
    await startIn((await p.shown())!);
    await server.spaces(trainer).removeClient(space);
    await p.refresh();
    expect(await storedSession()).toBeUndefined();
  });

  it('started before the phone had a space, belongs to the space its programs go to', async () => {
    const user = await server.newUser('individual');
    const pid = await createFromTemplate(TEST_TEMPLATE, 'mine');
    const day = (await db.days.where('programId').equals(pid).first())!;
    await startWorkout(pid, day.id, 1, 5_000);
    expect((await storedSession())?.spaceId).toBeUndefined();
    const { space } = await phone(user).refresh();
    expect((await currentSession())?.spaceId).toBe(space?.id);
  });
});

describe('a space loading', () => {
  /** `remote`, pulling `size` rows a page and calling `between` before each page after the first; with `failAt`, that page fails as if the connection dropped. */
  function paged(remote: Remote<RecordKind>, opts: { size: number; between?: () => Promise<void>; failAt?: number }): Remote<RecordKind> & { pages: number; from?: number } {
    const r = {
      pages: 0,
      /** Where the first page started. */
      from: undefined as number | undefined,
      push: (rows: Parameters<Remote<RecordKind>['push']>[0]) => remote.push(rows),
      async pull(after: number, _limit: number, kinds: readonly RecordKind[]) {
        r.pages++;
        r.from ??= after;
        if (r.pages === opts.failAt) throw new TypeError('Failed to fetch');
        if (r.pages > 1 && opts.between) {
          await pageStored(db, after, kinds);
          await opts.between();
        }
        return remote.pull(after, opts.size, kinds);
      },
    };
    return r;
  }

  /** Whether an edit to the shown space's records goes through now. */
  const canEdit = async () =>
    createFromTemplate(TEST_TEMPLATE, 'an edit').then(
      () => true,
      (e: unknown) => {
        if (e instanceof SpaceLoadingError) return false;
        throw e;
      },
    );

  it("after a switch, nothing changes the space until its first pull is done; the account's records still do", async () => {
    const { trainer, p, personal } = await trainerWithTwoSpaces();
    await p.switchTo(personal);
    expect(db.loadingSpace).toBe(true);
    expect(await canEdit()).toBe(false);
    await db.bodyEntries.add(entry('2026-12-05'));
    let midway: boolean | undefined;
    await syncSpace(db, paged(server.remote(trainer, personal.id), { size: 20, between: async () => void (midway ??= await canEdit()) }), personal.id);
    expect(midway).toBe(false);
    expect(db.loadingSpace).toBe(false);
    expect(await programNames()).toEqual(['program in my programs']);
    expect(await canEdit()).toBe(true);
  });

  it("a new phone's first sync: loading from entering the space until it's all here", async () => {
    const { trainer, client } = await trainerWithTwoSpaces();
    // The trainer's new phone: nothing on it yet.
    await db.delete();
    await db.open();
    const p = phone(trainer);
    const { space } = await p.refresh();
    expect(space?.id).not.toBe(client.id);
    expect(db.loadingSpace).toBe(true);
    await p.sync();
    expect(db.loadingSpace).toBe(false);
    expect(await programNames()).toEqual(['program in my programs']);
  });

  it("a new phone says it's loading from the moment the list of spaces is known until one is entered", async () => {
    const { trainer } = await trainerWithTwoSpaces();
    const other = await server.newUser('individual');
    for (const user of [trainer, other]) {
      await db.delete();
      await db.open();
      // The list is published (SyncStatus.spaces) when it's in, before a space is entered.
      const base = spaceList(async () => user);
      let atAnswer: string | undefined;
      const list = {
        ...base,
        async ask(request: Parameters<typeof base.ask>[0]) {
          const a = await base.ask(request);
          atAnswer = JSON.stringify(db.loading);
          return a;
        },
      };
      const { space } = await spaceLifecycle(db, server.spaces(user), list).refresh();
      expect(atAnswer).toBe(JSON.stringify({ space: '' }));
      if (user === trainer) expect(db.loading).toEqual({ space: space!.id });
      // An account with no spaces: nothing to load, and the phone is usable as it is.
      else expect([space, db.loading]).toEqual([undefined, undefined]);
    }
  });

  it('a screen opened while a new phone waits for its list of spaces leaves it saying loading until a space is entered', async () => {
    const { trainer } = await trainerWithTwoSpaces();
    await db.delete();
    await db.open();
    // A screen reads the loading state again as it opens (useLoading in ui/hooks.ts): here, while the list is on its way.
    const spaces = server.spaces(trainer);
    const slow = { ...spaces, mySpaces: async () => (await db.readLoading(), spaces.mySpaces()) };
    const seen: unknown[] = [];
    const stop = db.onLoadingChange(() => seen.push(db.loading));
    const { space } = await spaceLifecycle(db, slow, spaceList(async () => trainer)).refresh();
    stop();
    // Never undefined in between: with the list known and no load under way, the workout tab says "no programs yet".
    expect(seen).toEqual([{ space: '' }, { space: space!.id }]);
  });

  it("a screen opened as a switch starts doesn't show the space being cleared: it says loading from the start", async () => {
    const { p, personal } = await trainerWithTwoSpaces();
    const seen: unknown[] = [];
    const reads: Promise<void>[] = [];
    // The screen's read is asked for before the switch writes anything, and answered meanwhile.
    const stop = db.onLoadingChange(() => {
      seen.push(db.loading);
      reads.push(db.readLoading());
    });
    await p.switchTo(personal);
    stop();
    await Promise.all(reads);
    expect(seen).toEqual([{ space: personal.id }]);
  });

  it('an account with no space says loading only the first time it looks: later refreshes leave the screen as it is', async () => {
    const user = await server.newUser('individual');
    const life = spaceLifecycle(db, server.spaces(user), spaceList(async () => user));
    const seen: unknown[] = [];
    const stop = db.onLoadingChange(() => seen.push(db.loading));
    await life.refresh();
    expect(seen).toEqual([{ space: '' }, undefined]);
    seen.length = 0;
    // Later runs (a program being made, say): nothing changes on screen.
    await life.refresh();
    await life.refresh();
    expect(seen).toEqual([]);
    // Signed out and in again: the first look again.
    await life.forget();
    await life.refresh();
    expect(seen).toEqual([{ space: '' }, undefined]);
    stop();
  });

  describe('with its first page asked for before the sync (as a sync run does)', () => {
    /** `remote`, noting where each pull it's asked for starts. */
    const noting = (remote: Remote<RecordKind>) => {
      const from: number[] = [];
      return { from, push: remote.push.bind(remote), pull: (after: number, limit: number, kinds: readonly RecordKind[]) => (from.push(after), remote.pull(after, limit, kinds)) };
    };

    it('after a switch, the page goes into the loading space like any other, and the load ends as usual', async () => {
      const { trainer, p, personal } = await trainerWithTwoSpaces();
      await p.switchTo(personal);
      const remote = noting(paged(server.remote(trainer, personal.id), { size: 20 }));
      const early = await withFirstPage(db, spaceRecordSet(personal.id), remote);
      expect(remote.from).toEqual([0]);
      await syncSpace(db, early, personal.id);
      // The load used the page asked for early: nothing asked for the start again.
      expect(remote.from.filter((x) => x === 0)).toEqual([0]);
      expect(db.loadingSpace).toBe(false);
      expect(await programNames()).toEqual(['program in my programs']);
      expect(await canEdit()).toBe(true);
    });

    it("with programs of the phone's own, the page is staged, not shown, and merged when it's all in", async () => {
      const { trainer } = await trainerWithTwoSpaces();
      // The trainer's new phone, with a program made before signing in.
      await db.delete();
      await db.open();
      await createFromTemplate(TEST_TEMPLATE, 'mine');
      const p = phone(trainer);
      const { space } = await p.refresh();
      expect(space?.personal).toBe(true);
      let midway: { staged: number; names: string[] } | undefined;
      const remote = paged(server.remote(trainer, space!.id), { size: 20, between: async () => void (midway ??= { staged: await db.staged.count(), names: await programNames() }) });
      const early = await withFirstPage(db, spaceRecordSet(space!.id), remote);
      await syncSpace(db, early, space!.id);
      // After the early page: kept aside, and only the phone's own program shows.
      expect(midway?.staged).toBeGreaterThan(0);
      expect(midway?.names).toEqual(['mine']);
      expect(await db.staged.count()).toBe(0);
      expect(db.loading).toBeUndefined();
      expect((await programNames()).sort()).toEqual(['mine', 'program in my programs']);
    });

    it('closed halfway, the next run asks early for the page after the cursor, and the load carries on from there', async () => {
      const { trainer, p, personal } = await trainerWithTwoSpaces();
      await p.switchTo(personal);
      await expect(syncSpace(db, paged(server.remote(trainer, personal.id), { size: 20, failAt: 3 }), personal.id)).rejects.toThrow(/fetch/);
      db.close();
      await db.open();
      expect(db.loadingSpace).toBe(true);
      const rest = noting(paged(server.remote(trainer, personal.id), { size: 1000 }));
      const early = await withFirstPage(db, spaceRecordSet(personal.id), rest);
      const resumeAt = rest.from[0]!;
      expect(resumeAt).toBeGreaterThan(0);
      await syncSpace(db, early, personal.id);
      expect(rest.from.filter((x) => x === resumeAt)).toEqual([resumeAt]);
      expect(db.loadingSpace).toBe(false);
      expect(await programNames()).toEqual(['program in my programs']);
    });
  });

  it('closed halfway through a first pull, it opens still loading and carries on from where it got to', async () => {
    const { trainer, p, personal } = await trainerWithTwoSpaces();
    await p.switchTo(personal);
    const cut = paged(server.remote(trainer, personal.id), { size: 20, failAt: 3 });
    await expect(syncSpace(db, cut, personal.id)).rejects.toThrow(/fetch/);
    // Nothing here was the phone's own, so what came went straight into the space's tables,
    // where nothing shows it or changes it till it's all here.
    expect(await db.staged.count()).toBe(0);
    const program = (await db.programs.toArray())[0];
    expect(program).toBeDefined();

    // The app is closed and opened again.
    db.close();
    const reopened = new LiftDB(db.name);
    await reopened.open();
    expect(reopened.loadingSpace).toBe(true);
    await expect(reopened.programs.put({ ...withoutSyncMark(program as Program), name: 'x' })).rejects.toThrow(SpaceLoadingError);
    reopened.close();
    await db.open();
    expect(db.loadingSpace).toBe(true);

    // Back online: the pull goes on from its cursor, not from the start.
    const rest = paged(server.remote(trainer, personal.id), { size: 1000 });
    await syncSpace(db, rest, personal.id);
    expect(rest.from).toBeGreaterThan(0);
    expect(db.loadingSpace).toBe(false);
    expect(await programNames()).toEqual(['program in my programs']);
    expect(await canEdit()).toBe(true);
  });

  it('a phone from before this change, holding its whole space, opens and syncs as it always did', async () => {
    const { trainer, p, client } = await trainerWithTwoSpaces();
    // Such a phone has the space and its cursor, and no loading setting.
    expect(await getSetting(SPACE_LOADING)).toBeUndefined();
    db.close();
    await db.open();
    expect(db.loadingSpace).toBe(false);
    expect(await canEdit()).toBe(true);
    let midway: boolean | undefined;
    await syncSpace(db, paged(server.remote(trainer, client.id), { size: 20, between: async () => void (midway ??= db.loadingSpace) }), client.id);
    expect(midway ?? false).toBe(false);
    await p.sync();
    expect(await canEdit()).toBe(true);
  });

  it('programs made here before signing in stay usable while they go up to the personal space', async () => {
    const user = await server.newUser('individual');
    await createFromTemplate(TEST_TEMPLATE, 'mine');
    const p = phone(user);
    const { space } = await p.refresh();
    expect(space?.personal).toBe(true);
    expect(db.loadingSpace).toBe(false);
    expect(await canEdit()).toBe(true);
    await p.sync();
    expect(db.loadingSpace).toBe(false);
  });

  it('a catch-up after an update starts from 0, but the space is here: not a first load', async () => {
    const { trainer, client } = await trainerWithTwoSpaces();
    // Saved by an app that didn't know note replies yet.
    const key = `sync.cursor:${client.id}`;
    const saved = JSON.parse((await getSetting(key))!) as { rev: number; kinds: string[] };
    await setSetting(key, JSON.stringify({ rev: saved.rev, kinds: saved.kinds.filter((k) => k !== 'noteReplies') }));
    let midway: boolean | undefined;
    const remote = paged(server.remote(trainer, client.id), { size: 20, between: async () => void (midway ??= await canEdit()) });
    await syncSpace(db, remote, client.id);
    expect(remote.pages).toBeGreaterThan(2);
    expect(midway).toBe(true);
    expect(db.loadingSpace).toBe(false);
  });

  it("the sync run's own regenerating still works, and the space is loaded only after it", async () => {
    const { trainer, p, personal } = await trainerWithTwoSpaces();
    await p.switchTo(personal);
    const seen: { loading: boolean; programs: number }[] = [];
    await syncSpace(db, server.remote(trainer, personal.id), personal.id, {
      async settle(r) {
        seen.push({ loading: db.loadingSpace, programs: r.changedPrograms.size });
        for (const c of r.changedPrograms) await regenerate(c);
        // As if the sync had pulled a change that moves goals: it's written, and goes up.
        const ex = (await db.exercises.toCollection().first())!;
        if (seen.length === 1) await db.exercises.update(ex.id, { defaultSets: ex.defaultSets + 1 });
      },
    });
    expect(seen[0]).toEqual({ loading: true, programs: 1 });
    expect(db.loadingSpace).toBe(false);
    expect(await pendingCount(db)).toBe(0);
  });

  /** What the sync run does after each round. */
  const regenerating = async (r: SyncResult) => {
    for (const c of r.changedPrograms) await regenerate(c);
  };

  /**
   * The trainer's own space, holding besides its program an exercise added on the server with no
   * set plans yet (they come from regenerating) and a deleted program.
   */
  async function spaceToSettle() {
    const t = await trainerWithTwoSpaces();
    await t.p.switchTo(t.personal);
    await t.p.sync();
    const program = withoutSyncMark((await db.programs.toCollection().first())!);
    const ex = withoutSyncMark((await db.exercises.where('programId').equals(program.id).first())!);
    const day = withoutSyncMark((await db.days.get(ex.dayId))!);
    const at = Date.now();
    const write = (kind: string, data: { id: string; [k: string]: unknown }) => server.ownerWrite(t.personal.id, { kind, id: data.id, data: { ...data, updatedAt: at }, updated_at: at });
    await write('exercises', { ...ex, id: 'added-on-the-server', name: 'added on the server', order: 99 });
    await write('programs', { ...program, id: 'gone', name: 'gone', deletedAt: at });
    await write('days', { ...day, id: 'gone-day', programId: 'gone' });
    await write('exercises', { ...ex, id: 'gone-ex', programId: 'gone', dayId: 'gone-day' });
    // This phone switches away and back.
    await t.p.switchTo(t.client);
    await t.p.sync();
    await t.p.switchTo(t.personal);
    return t;
  }

  it('cut off just before the pull ends, reopened and resumed: everything pulled earlier is still settled', async () => {
    const { trainer, personal } = await spaceToSettle();
    // Every row arrives; the last, empty page doesn't.
    const real = server.remote(trainer, personal.id);
    const cut: Remote<RecordKind> = {
      push: (rows) => real.push(rows),
      async pull(after, limit, kinds) {
        const rows = await real.pull(after, limit, kinds);
        if (!rows.length) throw new TypeError('Failed to fetch');
        return rows;
      },
    };
    await expect(syncSpace(db, cut, personal.id, { settle: regenerating })).rejects.toThrow(/fetch/);
    // Here (nothing was the phone's own, so nothing was kept aside), but not settled.
    expect(await db.exercises.get('added-on-the-server')).toBeDefined();
    expect(await db.setPlans.where('exerciseId').equals('added-on-the-server').count()).toBe(0);
    db.close();
    await db.open();
    expect(db.loading).toBeDefined();

    // Resumed, the pull brings nothing new, but the space is settled before it counts as loaded.
    const seen: number[] = [];
    await syncSpace(db, real, personal.id, {
      async settle(r) {
        seen.push(r.pulled);
        await regenerating(r);
      },
    });
    expect(seen[0]).toBe(0);
    expect(db.loading).toBeUndefined();
    expect(await db.setPlans.where('exerciseId').equals('added-on-the-server').count()).toBeGreaterThan(0);
    // The deleted program is left as it is.
    expect(await db.setPlans.where('programId').equals('gone').count()).toBe(0);
  });

  it('a settling that fails leaves the space loading, and the next sync settles it all', async () => {
    const { trainer, personal } = await spaceToSettle();
    let fail = true;
    await expect(
      syncSpace(db, server.remote(trainer, personal.id), personal.id, {
        async settle(r) {
          await regenerating(r);
          if (fail) throw new Error('settling failed');
        },
      }),
    ).rejects.toThrow('settling failed');
    expect(db.loading).toBeDefined();
    // Rolled back with the settling's transaction.
    expect(await db.setPlans.where('exerciseId').equals('added-on-the-server').count()).toBe(0);
    fail = false;
    await syncSpace(db, server.remote(trainer, personal.id), personal.id, { settle: regenerating });
    expect(db.loading).toBeUndefined();
    expect(await db.setPlans.where('exerciseId').equals('added-on-the-server').count()).toBeGreaterThan(0);
  });

  it("no backup or program export from this phone while it's loading: they'd hold only part of the space", async () => {
    const { p, personal } = await trainerWithTwoSpaces();
    const pid = (await db.programs.toCollection().first())!.id;
    await p.switchTo(personal);
    await expect(phoneSnapshot(db)).rejects.toThrow(/still loading/);
    await expect(exportProgram(pid)).rejects.toThrow(/still loading/);
    await p.sync();
    expect((await phoneSnapshot(db)).spaces[0]?.records.programs).toHaveLength(1);
    await expect(exportProgram((await db.programs.toCollection().first())!.id)).resolves.toMatchObject({ program: { name: 'program in my programs' } });
  });
});
