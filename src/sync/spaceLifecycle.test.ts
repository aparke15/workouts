import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { ACTIVE_PROGRAM, db, setSetting } from '../db/db';
import { LAST_EXPORT, lastExportAt, setLastExportAt } from '../db/backup';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { currentSession, startWorkout, storedSession } from '../db/workout';
import type { BodyEntry, ID } from '../domain/types';
import { syncAccount } from './account';
import { pendingCount, syncOnce } from './engine';
import { settingScope, spaceLifecycle, type SpaceLifecycle } from './spaceLifecycle';
import { LAST_SYNCED, type SpaceInfo } from './status';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * The space lifecycle on one phone (the app's own database, on fake-indexeddb) against the real
 * schema in PGlite. Each test makes its own accounts and spaces.
 */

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
      if (space) await syncOnce(db, server.remote(user, space.id), space.id);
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
    const { p } = await trainerWithTwoSpaces();
    const full = await db.programs.toCollection().first();
    await startWorkout(full!.id, 'd', 1);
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
    expect(settingScope('workout.current')).toBe('phone');
    expect(settingScope('sync.refused.account:u')).toBe('account');
    expect(settingScope(LAST_SYNCED)).toBe('account');
    expect(settingScope(LAST_EXPORT)).toBe('phone');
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
