import 'fake-indexeddb/auto';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { beforeAll, expect, it } from 'vitest';
import { applyRestore, localLookup } from '../../src/db/backup';
import { db } from '../../src/db/db';
import { createFromTemplate } from '../../src/db/templates';
import { TEST_TEMPLATE } from '../../src/db/testFixtures';
import { parseBackup, planRestore, restoreTarget, type Backup } from '../../src/domain/backup';
import { ALL_KINDS, type Kind } from '../../src/domain/kinds';
import type { BaseRecord, ID } from '../../src/domain/types';
import { syncAccount } from '../../src/sync/account';
import { serverSnapshot } from '../../src/sync/backup';
import { pendingCount, syncSpace } from '../../src/sync/engine';
import { refusedRecords } from '../../src/sync/replicator';
import { spaceLifecycle, storedSpace } from '../../src/sync/spaceLifecycle';
import { TestServer } from '../../src/sync/testRemote';
import { START_TIMEOUT_MS } from '../../src/sync/testServer';

/*
 * A signed-in backup from web to iPhone and back, twice. Run it three times, with the Swift
 * SignedInRoundTripTests in between (ios/docs/phone-backups.md): each run picks up the newest file.
 * The real schema in PGlite, fake IndexedDB and synthetic data only.
 */
const directory = process.env.SIGNED_IN_REPLAY_DIR;
if (!directory) throw new Error('Set SIGNED_IN_REPLAY_DIR as described in ios/docs/phone-backups.md.');
const path = (name: string) => join(directory, name + '.json');
const read = (name: string) => JSON.parse(readFileSync(path(name), 'utf8')) as Backup;

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);

const snapshot = async (user: ID) =>
  serverSnapshot(db, { spaces: await server.spaces(user).mySpaces(), shown: await storedSpace(db), remote: (s) => server.remote(user, s), account: server.accountRemote(user) });

const write = (user: ID, space: ID, kind: Kind, row: BaseRecord) =>
  server.ownerWrite(space, { kind, id: row.id, data: row, updated_at: row.updatedAt });

/** Every row by kind and id, failing on one that's there twice. */
function rows(file: Backup, at: number): Map<string, BaseRecord> {
  const out = new Map<string, BaseRecord>();
  const from = { ...file.spaces[at]!.records, ...file.account } as Partial<Record<Kind, BaseRecord[]>>;
  for (const k of ALL_KINDS) {
    for (const r of from[k] ?? []) {
      expect(out.has(`${k}:${r.id}`), `${k}:${r.id} twice`).toBe(false);
      out.set(`${k}:${r.id}`, r);
    }
  }
  return out;
}

const changed = (a: Map<string, BaseRecord>, b: Map<string, BaseRecord>) => {
  expect([...b.keys()].sort()).toEqual([...a.keys()].sort());
  return [...a].filter(([k, r]) => { try { expect(b.get(k)).toEqual(r); return false; } catch { return true; } }).map(([k]) => k);
};

/** The account that owns the file's spaces, on a server that holds `held`. */
async function accountFor(file: Backup, held?: Backup): Promise<ID> {
  const user = await server.newUser('trainer');
  for (const s of file.spaces) {
    await server.pg.query('insert into public.spaces (id, name, personal, created_by) values ($1, $2, $3, $4)', [s.id, s.name, s.personal, user]);
    await server.pg.query(`insert into public.space_members (space_id, user_id, role) values ($1, $2, 'trainer')`, [s.id, user]);
  }
  for (const s of held?.spaces ?? []) {
    for (const k of ALL_KINDS) for (const r of (s.records as Partial<Record<Kind, BaseRecord[]>>)[k] ?? []) await write(user, s.id!, k, r);
  }
  for (const k of ALL_KINDS) {
    for (const r of (held?.account as Partial<Record<Kind, BaseRecord[]>> | undefined)?.[k] ?? []) {
      await server.ownerWriteAccount(user, { kind: k, id: r.id, data: r, updated_at: r.updatedAt });
    }
  }
  return user;
}

async function fresh() {
  await db.delete();
  await db.open();
}

/** Web's first file: a trainer's own space and a client's, with deleted rows. */
async function seed() {
  await fresh();
  const user = await server.newUser('trainer');
  const life = spaceLifecycle(db, server.spaces(user));
  const personal = await life.personalSpace([]);
  const client = await life.createClientSpace('robin');
  for (const [space, name] of [[client, 'robin block'], [personal, 'my block']] as const) {
    await life.switchTo(space);
    await syncSpace(db, server.remote(user, space.id), space.id);
    const program = await createFromTemplate(TEST_TEMPLATE, name);
    const plan = (await db.setPlans.where('programId').equals(program).first())!;
    const at = Date.now();
    for (const id of ['log-kept', 'log-late', 'log-deleted', 'log-later']) {
      await db.setLogs.add({ id, programId: program, exerciseId: plan.exerciseId, setPlanId: plan.id, week: 1, date: at, done: true, actualWeight: 65, actualReps: 10, createdAt: at, updatedAt: at });
    }
    await db.setLogs.update('log-deleted', { deletedAt: at + 1, updatedAt: at + 1 });
    await syncSpace(db, server.remote(user, space.id), space.id);
  }
  await db.bodyEntries.add({ id: 'w-2026-11-02', date: '2026-11-02', weight: 180, unit: 'lb', createdAt: 1, updatedAt: 1 });
  await syncAccount(db, server.accountRemote(user), user);
  expect(await pendingCount(db)).toBe(0);
  return snapshot(user);
}

/** Restores the iPhone's file `n` into every space, twice, and backs up again. */
async function passThrough(n: number): Promise<Backup> {
  const file = read(`phone-${n}`);
  const earlier = read(`web-${n}`);
  expect(file.source).toBe('server');
  expect(file.spaces.map((s) => [s.id, s.role, s.personal])).toEqual(earlier.spaces.map((s) => [s.id, s.role, s.personal]));
  // Only the set deleted in between differs from what web wrote.
  const gone = n === 1 ? 'setLogs:log-late' : 'setLogs:log-kept';
  expect(changed(rows(earlier, 0), rows(file, 0))).toEqual([gone]);
  expect(rows(file, 0).get(gone)?.deletedAt).toBeGreaterThan(0);
  expect(changed(rows(earlier, 1), rows(file, 1))).toEqual([]);

  await fresh();
  // An empty account the first time, then the one web already had.
  const user = await accountFor(file, n === 1 ? undefined : earlier);
  const life = spaceLifecycle(db, server.spaces(user));
  let merged = 0;
  for (const [i, s] of file.spaces.entries()) {
    const space = (await server.spaces(user).mySpaces()).find((x) => x.id === s.id)!;
    await life.switchTo(space);
    await syncSpace(db, server.remote(user, space.id), space.id);
    await syncAccount(db, server.accountRemote(user), user);
    const { backup, skipped } = parseBackup(JSON.parse(JSON.stringify(file)), Date.now());
    expect(Object.values(skipped).every((x) => x === 0)).toBe(true);
    expect(restoreTarget(backup.spaces[i]!, { syncOn: true, shown: (await life.shown())! })).toEqual({ ok: true, asClient: false });
    for (const again of [false, true]) {
      const count = await applyRestore(planRestore(await localLookup(), backup.spaces[i], backup.account, { asClient: false }));
      if (again) expect(count).toBe(0);
      else merged += count;
      await syncSpace(db, server.remote(user, space.id), space.id);
      await syncAccount(db, server.accountRemote(user), user);
      expect(await pendingCount(db)).toBe(0);
      expect(await refusedRecords(db)).toEqual([]);
    }
  }
  if (n === 2) expect(merged).toBe(1);
  const back = await snapshot(user);
  for (const i of [0, 1]) expect(changed(rows(file, i), rows(back, i))).toEqual([]);
  if (n === 2) return back;
  // Web deletes one set and changes another before the second trip.
  await life.switchTo((await server.spaces(user).mySpaces()).find((x) => x.id === file.spaces[0]!.id)!);
  await syncSpace(db, server.remote(user, file.spaces[0]!.id!), file.spaces[0]!.id!);
  const at = Date.now();
  await db.setLogs.update('log-later', { deletedAt: at, updatedAt: at });
  await db.setLogs.update('log-kept', { actualReps: 12, updatedAt: at });
  return snapshot(user);
}

it('takes a signed-in backup through the iPhone', async () => {
  const [step, file] = !existsSync(path('web-1')) ? [1, await seed()] : !existsSync(path('phone-2')) ? [2, await passThrough(1)] : [3, await passThrough(2)];
  const names = ['log-deleted', 'log-kept', 'log-late', 'log-later'];
  const own = file.spaces[0]!.records.setLogs!.filter((r) => r.id.startsWith('log-'));
  expect(own.map((r) => r.id).sort()).toEqual(names);
  expect(own.filter((r) => !r.deletedAt).map((r) => r.id).sort()).toEqual([['log-kept', 'log-late', 'log-later'], ['log-kept'], []][step - 1]);
  // The other space never loses a set.
  expect(file.spaces[1]!.records.setLogs!.filter((r) => !r.deletedAt)).toHaveLength(3);
  writeFileSync(path(`web-${step}`), JSON.stringify(file), { flag: 'wx' });
}, 120_000);
