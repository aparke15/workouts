import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { LiftDB, SpaceLoadingError, db } from '../db/db';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import type { Backup } from '../domain/backup';
import type { BaseRecord, BodyEntry, Day, ID, Program, SetLog, SetPlan } from '../domain/types';
import { syncAccount } from './account';
import { phoneSnapshot, serverSnapshot, SpacesChanged, type BackupProgress } from './backup';
import { applyRestore, localLookup } from '../db/backup';
import { withoutSyncMark } from '../db/db';
import { parseBackup, planRestore, restoreTarget } from '../domain/backup';
import { CLIENT_WRITABLE, pendingCount, syncSpace } from './engine';
import { REFUSED_PREFIX, refusedRecords } from './replicator';
import { clearSpace, spaceLifecycle, storedSpace } from './spaceLifecycle';
import type { SpaceInfo } from './status';
import { SteeredRemote, TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * Making a backup against the real schema in PGlite (docs/adr/0001-sync-tests-run-the-real-schema.md):
 * what each account's file holds, read the way sync reads it.
 */

// Each test builds a trainer, spaces and programs on the real schema: slower than most on a busy machine.
vi.setConfig({ testTimeout: 30_000 });

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);
beforeEach(async () => {
  await db.delete();
  await db.open();
});

const entry = (date: string, updatedAt = 1): BodyEntry => ({ id: `w-${date}`, date, weight: 180, unit: 'lb', createdAt: 1, updatedAt });

/** Shows `space` on this phone and adds a program to it (synced), returning the program's id. */
async function programIn(user: ID, space: SpaceInfo, name: string): Promise<ID> {
  const life = spaceLifecycle(db, server.spaces(user));
  await life.switchTo(space);
  await syncSpace(db, server.remote(user, space.id), space.id);
  const id = await createFromTemplate(TEST_TEMPLATE, name);
  await syncSpace(db, server.remote(user, space.id), space.id);
  return id;
}

/** A logged set for the first set plan of `program`, as the app writes one. */
async function setLogFor(program: ID, id: string, updatedAt = Date.now()): Promise<SetLog> {
  const plan = (await db.setPlans.where('programId').equals(program).first())!;
  return { id, programId: program, exerciseId: plan.exerciseId, setPlanId: plan.id, week: 1, date: updatedAt, done: true, actualWeight: 65, actualReps: 10, createdAt: updatedAt, updatedAt };
}

/** `user`'s backup from the server, on this phone (showing the space it shows). */
const snapshot = async (user: ID, onProgress?: (p: BackupProgress) => void) =>
  serverSnapshot(db, { spaces: server.spaces(user).mySpaces, remote: (s) => server.remote(user, s), account: server.accountRemote(user) }, { onProgress });

const section = (b: Backup, id: ID) => b.spaces.find((s) => s.id === id)!;
const ids = (rows: { id: string }[] | undefined) => (rows ?? []).map((r) => r.id).sort();

/** A trainer with a personal space and two client spaces; Sam has joined and logged a set. */
async function trainer() {
  const user = await server.newUser('trainer');
  const life = spaceLifecycle(db, server.spaces(user));
  const personal = await life.personalSpace([]);
  const sam = await life.createClientSpace('sam');
  const alex = await life.createClientSpace('alex');
  const mine = await programIn(user, personal, 'my block');
  const untouched = await programIn(user, alex, 'alex block');
  const samProgram = await programIn(user, sam, 'sam block');
  const samLog = await setLogFor(samProgram, 'sam-log-1');
  const client = await server.newClient(sam.inviteCode!);
  await server.remote(client, sam.id).push([{ kind: 'setLogs', id: samLog.id, data: samLog, updated_at: samLog.updatedAt }]);
  await server.accountRemote(user).push([{ kind: 'bodyEntries', id: 'w-2026-11-02', data: entry('2026-11-02'), updated_at: 1 }]);
  return { user, life, personal, sam, alex, mine, untouched, samProgram, samLog, client };
}

describe('a backup from the server', () => {
  it("holds every space the trainer trains and the account's records; rows a pull would drop stay out", async () => {
    const t = await trainer();
    // Written past push_records: a pull drops it, and so does a backup.
    await server.ownerWrite(t.personal.id, { kind: 'programs', id: 'nameless', data: { id: 'nameless', updatedAt: 1 }, updated_at: 1 });
    const b = await snapshot(t.user);
    expect(b).toMatchObject({ format: 'liftlog-backup', version: 1, source: 'server' });
    expect(b.spaces.map((s) => [s.name, s.role, s.personal])).toEqual([
      ['my programs', 'trainer', true],
      ['alex', 'trainer', false],
      ['sam', 'trainer', false],
    ]);
    expect(ids(section(b, t.personal.id).records.programs)).toEqual([t.mine]);
    expect(ids(section(b, t.alex.id).records.programs)).toEqual([t.untouched]);
    expect(ids(section(b, t.sam.id).records.setLogs)).toEqual(['sam-log-1']);
    expect(section(b, t.sam.id).records.days?.length).toBe(TEST_TEMPLATE.days.length);
    expect(ids(b.account.bodyEntries)).toEqual(['w-2026-11-02']);
    // Keyed by every kind, so a kind added later comes along with no change.
    expect(Object.keys(section(b, t.sam.id).records).length).toBeGreaterThanOrEqual(8);
    // No emails anywhere in the file.
    expect(JSON.stringify(b)).not.toMatch(/@example\.test/);
  });

  it('reads a big space page by page', async () => {
    const t = await trainer();
    const log = await setLogFor(t.samProgram, 'x');
    await server.pg.query(
      `insert into public.records (space_id, kind, id, data, updated_at, rev)
       select $1, 'setLogs', 'bulk-' || g, $2::jsonb || jsonb_build_object('id', 'bulk-' || g), 1, nextval('public.records_rev') from generate_series(1, 2500) g`,
      [t.alex.id, JSON.stringify({ ...log, updatedAt: 1, createdAt: 1 })],
    );
    const seen: BackupProgress[] = [];
    const b = await snapshot(t.user, (p) => seen.push(p));
    expect(section(b, t.alex.id).records.setLogs?.length).toBe(2500);
    expect(seen.some((p) => p.records > 2000 && p.space === 2)).toBe(true);
    expect(seen.at(-1)).toMatchObject({ space: 4, spaces: 3 });
  });

  it('holds a row once, as it was last read, when it changes on the server between two pages', async () => {
    const t = await trainer();
    // Alex's space isn't the shown one, so nothing from this phone is laid over it.
    expect((await storedSpace(db))?.id).toBe(t.sam.id);
    const alex = new SteeredRemote(server.remote(t.user, t.alex.id));
    let gone: ID | undefined;
    alex.onPull = async (page) => {
      if (gone) return;
      const program = page.find((r) => r.kind === 'programs')!;
      const day = page.find((r) => r.kind === 'days')!;
      gone = day.id;
      // Alex's phone changes two rows already read: each gets a newer rev, so it's read again.
      const at = Date.now() + 1000;
      await server.remote(t.user, t.alex.id).push([
        { kind: 'programs', id: program.id, data: { ...program.data, name: 'renamed meanwhile', updatedAt: at } as BaseRecord, updated_at: at },
        { kind: 'days', id: day.id, data: { ...day.data, deletedAt: at, updatedAt: at }, updated_at: at },
      ]);
    };
    const file = await serverSnapshot(db, {
      spaces: server.spaces(t.user).mySpaces,
      remote: (s) => (s === t.alex.id ? alex : server.remote(t.user, s)),
      account: server.accountRemote(t.user),
    });
    expect(alex.pulled.filter((r) => r.id === t.untouched || r.id === gone)).toHaveLength(4);
    const rows = section(file, t.alex.id).records;
    expect(rows.programs).toEqual([expect.objectContaining({ id: t.untouched, name: 'renamed meanwhile' })]);
    expect(rows.days).toHaveLength(TEST_TEMPLATE.days.length);

    // The file goes back in, on an empty phone.
    await db.delete();
    await db.open();
    await restoreInto(file, file.spaces.findIndex((s) => s.id === t.alex.id));
    expect((await db.programs.get(t.untouched))?.name).toBe('renamed meanwhile');
    expect((await db.days.get(gone!))?.deletedAt).toBeGreaterThan(0);
  });

  it("lays this phone's unpushed changes over the shown space when they're as new", async () => {
    const t = await trainer();
    await t.life.switchTo(t.personal);
    await syncSpace(db, server.remote(t.user, t.personal.id), t.personal.id);
    const [p] = await db.programs.toArray();
    const day = (await db.days.where('programId').equals(p!.id).first())!;
    await db.programs.update(p!.id, { name: 'renamed here', updatedAt: p!.updatedAt + 1000 });
    // An unpushed edit older than the server's copy loses, as it would in a pull.
    await server.remote(t.user, t.personal.id).push([{ kind: 'days', id: day.id, data: { ...day, name: 'renamed on another phone', updatedAt: day.updatedAt + 2000 } as BaseRecord, updated_at: day.updatedAt + 2000 }]);
    await db.days.update(day.id, { name: 'older edit here', updatedAt: day.updatedAt + 1000 });
    // ...and so does the account's.
    await db.bodyEntries.add(entry('2026-12-01', 5));
    const b = await snapshot(t.user);
    const mine = section(b, t.personal.id).records;
    expect(mine.programs?.find((x) => x.id === p!.id)).toMatchObject({ name: 'renamed here' });
    expect(mine.days?.find((x) => x.id === day.id)).toMatchObject({ name: 'renamed on another phone' });
    expect(ids(b.account.bodyEntries)).toEqual(['w-2026-11-02', 'w-2026-12-01']);
    // Only the shown space gets them.
    expect(section(b, t.sam.id).records.programs?.some((x) => (x as Program).name === 'renamed here')).toBe(false);
  });

  it("keeps each space's changes in its own section when another tab switches spaces while the server is read", async () => {
    const t = await trainer();
    await t.life.switchTo(t.personal);
    await syncSpace(db, server.remote(t.user, t.personal.id), t.personal.id);
    const soon = Date.now() + 1000;
    await db.programs.update(t.mine, { name: 'renamed here', updatedAt: soon });
    // The other tab, on its own connection. Once the first page has been read, it sends the
    // rename, switches to alex's space and changes a program there.
    const other = new LiftDB(db.name);
    const elsewhere = async () => {
      await syncSpace(other, server.remote(t.user, t.personal.id), t.personal.id);
      await spaceLifecycle(other, server.spaces(t.user)).switchTo(t.alex);
      await syncSpace(other, server.remote(t.user, t.alex.id), t.alex.id);
      await other.programs.update(t.untouched, { name: "alex's, renamed", updatedAt: soon });
    };
    const mine = new SteeredRemote(server.remote(t.user, t.personal.id));
    let switched: Promise<void> | undefined;
    mine.onPull = () => (switched ??= elsewhere());
    const b = await serverSnapshot(db, {
      spaces: server.spaces(t.user).mySpaces,
      remote: (s) => (s === t.personal.id ? mine : server.remote(t.user, s)),
      account: server.accountRemote(t.user),
    });
    other.close();
    expect((await storedSpace(db))?.id).toBe(t.alex.id);
    expect(section(b, t.personal.id).records.programs).toEqual([expect.objectContaining({ id: t.mine, name: 'renamed here' })]);
    expect(ids(section(b, t.alex.id).records.programs)).toEqual([t.untouched]);
  });

  it('keeps an edit that sync sends while the server is being read', async () => {
    const t = await trainer();
    await t.life.switchTo(t.personal);
    await syncSpace(db, server.remote(t.user, t.personal.id), t.personal.id);
    const [p] = await db.programs.toArray();
    await db.programs.update(p!.id, { name: 'renamed here', updatedAt: p!.updatedAt + 1000 });
    await db.bodyEntries.add(entry('2026-12-01', 5));
    // Sync runs after the last page with rows: what it sends is too late for the pages read, and no longer waits here.
    const space = new SteeredRemote(server.remote(t.user, t.personal.id));
    space.onPull = async (page) => {
      if (!page.length) await syncSpace(db, server.remote(t.user, t.personal.id), t.personal.id);
    };
    const account = new SteeredRemote(server.accountRemote(t.user));
    account.onPull = async (page) => {
      if (!page.length) await syncAccount(db, server.accountRemote(t.user), t.user);
    };
    const b = await serverSnapshot(db, {
      spaces: server.spaces(t.user).mySpaces,
      remote: (s) => (s === t.personal.id ? space : server.remote(t.user, s)),
      account,
    });
    expect(await pendingCount(db)).toBe(0);
    expect(section(b, t.personal.id).records.programs).toEqual([expect.objectContaining({ id: p!.id, name: 'renamed here' })]);
    expect(ids(b.account.bodyEntries)).toEqual(['w-2026-11-02', 'w-2026-12-01']);
  });

  it('makes no file when the trainer removes the client halfway: the rest would be missing', async () => {
    const t = await trainer();
    const sams = new SteeredRemote(server.remote(t.client, t.sam.id));
    sams.pageSize = 5;
    let removed: Promise<SpaceInfo> | undefined;
    sams.onPull = async () => void (await (removed ??= server.spaces(t.user).removeClient(t.sam.id)));
    const made = serverSnapshot(db, { spaces: server.spaces(t.client).mySpaces, remote: () => sams, account: server.accountRemote(t.client) });
    await expect(made).rejects.toThrow(SpacesChanged);
    // Nothing told it so: the page after that was just empty.
    expect(sams.pulled).toHaveLength(5);
  });

  it("gives a client their own training from the trainer's space, not the trainer's other programs", async () => {
    const t = await trainer();
    // A second program in Sam's space, not started yet: the trainer's, not Sam's training.
    const later = await programIn(t.user, t.sam, 'next block');
    const b = await snapshot(t.client);
    expect(b.spaces.map((s) => [s.id, s.role])).toEqual([[t.sam.id, 'client']]);
    const rows = b.spaces[0]!.records;
    expect(ids(rows.setLogs)).toEqual(['sam-log-1']);
    expect(ids(rows.programs)).toEqual([t.samProgram]);
    expect(rows.days?.every((d) => (d as Day).programId === t.samProgram)).toBe(true);
    expect(rows.setPlans?.some((p) => (p as SetPlan).programId === later)).toBe(false);
    expect(rows.setPlans?.length).toBeGreaterThan(0);
  });

  it('holds a set the server refused: this phone has the only copy', async () => {
    const t = await trainer();
    const log = await setLogFor(t.samProgram, 'refused-log');
    await db.syncWrite(async () => {
      await db.setLogs.put(log);
      await db.settings.put({ key: `${REFUSED_PREFIX}:${t.sam.id}`, value: JSON.stringify([{ kind: 'setLogs', id: log.id, reason: 'invalid' }]) });
    });
    const b = await snapshot(t.user);
    expect(ids(section(b, t.sam.id).records.setLogs)).toEqual(['refused-log', 'sam-log-1']);
  });

  it("isn't made with the part of a space that had loaded when it was deleted elsewhere", async () => {
    const t = await trainer();
    await t.life.switchTo(t.alex);
    await server.spaces(t.user).deleteSpace(t.alex.id);
    await expect(snapshot(t.user)).rejects.toThrow(SpaceLoadingError);
  });

  it("keeps what's on a phone that hasn't entered a space yet", async () => {
    const user = await server.newUser('individual');
    await createFromTemplate(TEST_TEMPLATE, 'made before the first sync');
    const b = await snapshot(user);
    expect(b.spaces.map((s) => [s.id, s.name])).toEqual([[null, 'this phone']]);
    expect(b.spaces[0]!.records.programs?.map((p) => (p as Program).name)).toEqual(['made before the first sync']);
  });
});

describe('a backup from this phone', () => {
  it('holds the shown space with deleted rows, and the account', async () => {
    await db.programs.add({ id: 'p1', name: 'kept', weeks: 6, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 });
    await db.programs.add({ id: 'p2', name: 'gone', weeks: 6, notes: '', isTemplate: false, createdAt: 1, updatedAt: 2, deletedAt: 2 });
    await db.bodyEntries.add(entry('2026-12-01'));
    const b = await phoneSnapshot(db);
    expect(b.source).toBe('phone');
    expect(b.spaces).toHaveLength(1);
    expect(b.spaces[0]).toMatchObject({ id: null, name: 'this phone', role: 'trainer', personal: true });
    expect(ids(b.spaces[0]!.records.programs)).toEqual(['p1', 'p2']);
    // No sync bookkeeping in the file.
    expect(JSON.stringify(b)).not.toContain('dirty');
    expect(ids(b.account.bodyEntries)).toEqual(['w-2026-12-01']);
  });

  it("offline as a client: only the client's training, from what's here", async () => {
    const t = await trainer();
    const later = await programIn(t.user, t.sam, 'next block');
    // This phone becomes the client's, showing Sam's space.
    await spaceLifecycle(db, server.spaces(t.user)).forget();
    const life = spaceLifecycle(db, server.spaces(t.client));
    await life.refresh();
    await syncSpace(db, server.remote(t.client, t.sam.id), t.sam.id);
    await syncAccount(db, server.accountRemote(t.client), t.client);
    const b = await phoneSnapshot(db);
    expect(b.spaces[0]).toMatchObject({ id: t.sam.id, role: 'client' });
    expect(ids(b.spaces[0]!.records.programs)).toEqual([t.samProgram]);
    expect(b.spaces[0]!.records.programs?.some((p) => p.id === later)).toBe(false);
  });
});

/** Restores `file`'s section `at` into this phone (as the account screen does), returning the plan. */
async function restoreInto(file: Backup, at: number, asClient = false) {
  const { backup } = parseBackup(JSON.parse(JSON.stringify(file)) as unknown, Date.now());
  const plan = planRestore(await localLookup(), backup.spaces[at], backup.account, { asClient });
  await applyRestore(plan);
  return plan;
}

describe('restoring, then syncing', () => {
  it("into a new account's own space: the rows land on the server", async () => {
    const t = await trainer();
    await t.life.switchTo(t.personal);
    const file = await snapshot(t.user);
    // A new account on a wiped phone.
    await t.life.forget();
    const user = await server.newUser('individual');
    const life = spaceLifecycle(db, server.spaces(user));
    const mine = await life.personalSpace([]);
    await life.switchTo(mine);
    await syncSpace(db, server.remote(user, mine.id), mine.id);
    const at = file.spaces.findIndex((s) => s.personal);
    expect(restoreTarget(file.spaces[at]!, { syncOn: true, shown: (await life.shown())! })).toEqual({ ok: true, asClient: false });
    const plan = await restoreInto(file, at);
    expect(plan.space.added).toBeGreaterThan(0);
    await syncSpace(db, server.remote(user, mine.id), mine.id);
    expect(await pendingCount(db)).toBe(0);
    expect(await refusedRecords(db)).toEqual([]);
    const again = await snapshot(user);
    expect(ids(section(again, mine.id).records.programs)).toEqual([t.mine]);
    expect(ids(again.account.bodyEntries)).toEqual(['w-2026-11-02']);
  });

  it("a row newer on the server wins over the file's; a row too large never reaches the push", async () => {
    const t = await trainer();
    await t.life.switchTo(t.personal);
    await syncSpace(db, server.remote(t.user, t.personal.id), t.personal.id);
    const file = await snapshot(t.user);
    const program = (await db.programs.get(t.mine))!;
    // Renamed on another phone after the backup.
    await server.remote(t.user, t.personal.id).push([{ kind: 'programs', id: program.id, data: { ...withoutSyncMark(program), name: 'renamed elsewhere', updatedAt: program.updatedAt + 1000 } as BaseRecord, updated_at: program.updatedAt + 1000 }]);
    // A row too large for the server, slipped into the file.
    file.spaces[0]!.records.programs!.push({ ...withoutSyncMark(program), id: 'huge', notes: 'x'.repeat(99_990) } as BaseRecord);
    // This phone is wiped and shows the space again. Nothing goes in until it has loaded.
    await clearSpace(db);
    await t.life.switchTo(t.personal);
    await expect(restoreInto(file, 0)).rejects.toThrow(SpaceLoadingError);
    await syncSpace(db, server.remote(t.user, t.personal.id), t.personal.id);
    const plan = await restoreInto(file, 0);
    expect(plan.put.some((p) => p.row.id === 'huge')).toBe(false);
    await syncSpace(db, server.remote(t.user, t.personal.id), t.personal.id);
    expect((await db.programs.get(t.mine))?.name).toBe('renamed elsewhere');
    expect(await db.programs.get('huge')).toBeUndefined();
    expect(await refusedRecords(db)).toEqual([]);
  });

  it("a client's section goes back into their trainer's space with only what a client may push", async () => {
    const t = await trainer();
    const file = await snapshot(t.client);
    // The file has a set the server doesn't (logged on a phone that never synced), and the
    // trainer's program under a newer name: the client may put back only the first.
    const records = file.spaces[0]!.records;
    records.setLogs!.push({ ...t.samLog, id: 'sam-log-2', updatedAt: t.samLog.updatedAt + 1000 } as BaseRecord);
    const program = records.programs!.find((p) => p.id === t.samProgram)!;
    Object.assign(program, { name: 'renamed in the file', updatedAt: program.updatedAt + 1000 });
    // The client's phone, wiped, showing Sam's space once it has loaded.
    await t.life.forget();
    const life = spaceLifecycle(db, server.spaces(t.client));
    await life.refresh();
    await syncSpace(db, server.remote(t.client, t.sam.id), t.sam.id, { writable: CLIENT_WRITABLE });
    const shown = (await life.shown())!;
    expect(restoreTarget(file.spaces[0]!, { syncOn: true, shown })).toEqual({ ok: true, asClient: true });
    const plan = await restoreInto(file, 0, true);
    expect(plan.space.trainers).toBeGreaterThan(0);
    expect(plan.put.some((p) => p.kind === 'programs' || p.kind === 'days' || p.kind === 'exercises')).toBe(false);
    expect(plan.put.some((p) => p.row.id === 'sam-log-2')).toBe(true);
    await syncSpace(db, server.remote(t.client, t.sam.id), t.sam.id, { writable: CLIENT_WRITABLE });
    expect(await pendingCount(db)).toBe(0);
    expect(await refusedRecords(db)).toEqual([]);
    expect((await db.setLogs.get('sam-log-2'))?.done).toBe(true);
    expect((await db.programs.get(t.samProgram))?.name).toBe('sam block');
  });
});
