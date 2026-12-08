import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { db } from '../db/db';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import type { Backup } from '../domain/backup';
import type { BaseRecord, BodyEntry, Day, ID, Program, SetLog, SetPlan } from '../domain/types';
import { syncAccount } from './account';
import { phoneSnapshot, serverSnapshot, type BackupProgress } from './backup';
import { syncOnce } from './engine';
import { spaceLifecycle, storedSpace } from './spaceLifecycle';
import type { SpaceInfo } from './status';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * Making a backup against the real schema in PGlite (docs/adr/0001-sync-tests-run-the-real-schema.md):
 * what each account's file holds, read the way sync reads it.
 */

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
  const id = await createFromTemplate(TEST_TEMPLATE, name);
  await syncOnce(db, server.remote(user, space.id), space.id);
  return id;
}

/** A logged set for the first set plan of `program`, as the app writes one. */
async function setLogFor(program: ID, id: string, updatedAt = Date.now()): Promise<SetLog> {
  const plan = (await db.setPlans.where('programId').equals(program).first())!;
  return { id, programId: program, exerciseId: plan.exerciseId, setPlanId: plan.id, week: 1, date: updatedAt, done: true, actualWeight: 65, actualReps: 10, createdAt: updatedAt, updatedAt };
}

/** `user`'s backup from the server, on this phone (showing the space it shows). */
const snapshot = async (user: ID, onProgress?: (p: BackupProgress) => void) =>
  serverSnapshot(db, { spaces: await server.spaces(user).mySpaces(), shown: await storedSpace(db), remote: (s) => server.remote(user, s), account: server.accountRemote(user) }, { onProgress });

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

  it("lays this phone's unpushed changes over the shown space when they're as new", async () => {
    const t = await trainer();
    await t.life.switchTo(t.personal);
    await syncOnce(db, server.remote(t.user, t.personal.id), t.personal.id);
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
    await syncOnce(db, server.remote(t.client, t.sam.id), t.sam.id);
    await syncAccount(db, server.accountRemote(t.client), t.client);
    const shown = (await life.shown())!;
    const b = await phoneSnapshot(db, shown);
    expect(b.spaces[0]).toMatchObject({ id: t.sam.id, role: 'client' });
    expect(ids(b.spaces[0]!.records.programs)).toEqual([t.samProgram]);
    expect(b.spaces[0]!.records.programs?.some((p) => p.id === later)).toBe(false);
  });
});
