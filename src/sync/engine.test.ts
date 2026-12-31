import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { LiftDB, RECORD_KINDS, db as appDb, withoutSyncMark, type RecordKind } from '../db/db';
import { loadProgram, logSet, regenerate, updateExercise } from '../db/repo';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { createFromTemplate } from '../db/templates';
import type { Day, NoteReply, Program } from '../domain/types';
import { CLIENT_WRITABLE, pendingCount, spaceRecordSet, syncOnce, syncSpace } from './engine';
import { clearSpace } from './spaceLifecycle';
import { refusedRecords, replicate, withFirstPage, type Remote } from './replicator';
import { SteeredRemote, TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

let n = 0;
const fresh = () => new LiftDB(`device-${++n}`);

const program = (id: string, name: string, updatedAt: number): Program => ({ id, name, weeks: 6, notes: '', isTemplate: false, createdAt: 1, updatedAt });
const day = (id: string, programId: string, name: string, updatedAt: number): Day => ({ id, programId, name, order: 0, type: 'strength', createdAt: 1, updatedAt });

let server: TestServer;
let SPACE: string;
let inviteCode: string;
/** The trainer's phones, all signed in to the same account. */
let remote: SteeredRemote<RecordKind>;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);
beforeEach(async () => {
  const s = await server.newSpace();
  SPACE = s.space;
  inviteCode = s.inviteCode;
  remote = new SteeredRemote(server.remote(s.trainer, s.space));
});

describe('sync engine', () => {
  it('marks local writes dirty and leaves synced rows clean', async () => {
    const a = fresh();
    await a.programs.add(program('p1', 'block 1', 10));
    await a.days.add(day('d1', 'p1', 'strength a', 10));
    expect(await pendingCount(a)).toBe(2);
    const r = await syncOnce(a, remote, SPACE);
    expect(r.pushed).toBe(2);
    expect(await pendingCount(a)).toBe(0);

    const b = fresh();
    await syncOnce(b, remote, SPACE);
    expect(await b.programs.get('p1')).toEqual(program('p1', 'block 1', 10));
    expect(await pendingCount(b)).toBe(0);
    // A later local edit is dirty again.
    await b.programs.update('p1', { name: 'renamed', updatedAt: 20 });
    expect(await pendingCount(b)).toBe(1);
  });

  it('does not count records made here as changes when they come back with their keys reordered', async () => {
    const a = fresh();
    await a.programs.add(program('p1', 'block 1', 10));
    await a.days.add({ ...day('d1', 'p1', 'strength a', 10), notes: undefined } as Day);
    const r = await syncOnce(a, remote, SPACE);
    expect(remote.pulled.map((row) => row.id).sort()).toEqual(['d1', 'p1']);
    expect(r).toMatchObject({ pushed: 2, pulled: 0 });
    expect([...r.changedPrograms]).toEqual([]);
    expect(await pendingCount(a)).toBe(0);
  });

  it('last write wins per record, on both devices', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('p1', 'block 1', 10));
    await a.days.add(day('d1', 'p1', 'strength a', 10));
    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);

    // Offline on both: a renames the program, b renames it later and also edits the day.
    await a.programs.update('p1', { name: 'from a', updatedAt: 30 });
    await b.programs.update('p1', { name: 'from b', updatedAt: 40 });
    await a.days.update('d1', { name: 'day from a', updatedAt: 50 });
    await b.days.update('d1', { name: 'day from b', updatedAt: 45 });

    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await syncOnce(a, remote, SPACE);

    for (const d of [a, b]) {
      expect((await d.programs.get('p1'))?.name).toBe('from b');
      expect((await d.days.get('d1'))?.name).toBe('day from a');
      expect(await pendingCount(d)).toBe(0);
    }
  });

  it('adopts the winner when its push loses (e.g. a slow clock)', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('p1', 'block 1', 10));
    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await a.programs.update('p1', { name: 'newer', updatedAt: 100 });
    await syncOnce(a, remote, SPACE);
    // b hasn't pulled yet and its clock is behind.
    await b.programs.update('p1', { name: 'older', updatedAt: 50 });
    await syncOnce(b, remote, SPACE);
    expect((await b.programs.get('p1'))?.name).toBe('newer');
    expect(await pendingCount(b)).toBe(0);
  });

  it('two edits with the same timestamp: both phones end up with the same copy', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('p1', 'v1', 10));
    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await a.programs.update('p1', { name: 'from a', updatedAt: 20 });
    await b.programs.update('p1', { name: 'from b', updatedAt: 20 });
    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await syncOnce(a, remote, SPACE);
    const name = (await a.programs.get('p1'))?.name;
    expect(['from a', 'from b']).toContain(name);
    expect((await b.programs.get('p1'))?.name).toBe(name);
    expect(await pendingCount(a)).toBe(0);
    expect(await pendingCount(b)).toBe(0);
  });

  it('a record the server refuses stays on the phone and stops being sent, and the rest still syncs', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('p1', 'block', 10));
    await a.days.add({ ...day('big', 'p1', 'huge', 10), notes: 'x'.repeat(100_001) } as Day);
    const r = await syncOnce(a, remote, SPACE);
    expect(r).toMatchObject({ pushed: 1, refused: 1 });
    expect(await pendingCount(a)).toBe(0);
    expect((await refusedRecords(a)).map((x) => [x.kind, x.id, x.reason, x.data?.id])).toEqual([['days', 'big', 'too large', 'big']]);
    await syncOnce(b, remote, SPACE);
    expect(await b.programs.get('p1')).toBeDefined();
    expect(await b.days.get('big')).toBeUndefined();

    // Not sent again on later syncs...
    const pushed: string[] = [];
    remote.onPush = (rows) => void pushed.push(...rows.map((x) => x.id));
    await syncOnce(a, remote, SPACE);
    expect(pushed).toEqual([]);
    // ...until it's edited: then it goes up, and it's off the list.
    await a.days.update('big', { notes: '', updatedAt: 20 });
    await syncOnce(a, remote, SPACE);
    expect(pushed).toEqual(['big']);
    expect(await refusedRecords(a)).toEqual([]);
    await syncOnce(b, remote, SPACE);
    expect((await b.days.get('big'))?.updatedAt).toBe(20);
  });

  const tooLarge = 'x'.repeat(100_001);
  const refusedList = async (d: LiftDB) => (await refusedRecords(d)).map((x) => [x.id, x.reason]).sort();

  it('a refused edit is not overwritten by a server copy that is older or the same age', async () => {
    const a = fresh();
    const b = fresh();
    await a.days.bulkAdd([day('d1', 'p1', 'v1', 10), day('d2', 'p1', 'v1', 10)]);
    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await b.days.update('d1', { name: 'theirs', updatedAt: 15 });
    await b.days.update('d2', { name: 'theirs', updatedAt: 20 });
    await syncOnce(b, remote, SPACE);
    for (const id of ['d1', 'd2']) await a.days.update(id, { name: 'mine', notes: tooLarge, updatedAt: 20 });
    const mine = (await a.days.orderBy('id').toArray()).map(withoutSyncMark);

    expect(await syncOnce(a, remote, SPACE)).toMatchObject({ refused: 2, pulled: 0 });
    const stillMine = async () => {
      expect(await a.days.orderBy('id').toArray()).toEqual(mine);
      expect(await refusedList(a)).toEqual([['d1', 'too large'], ['d2', 'too large']]);
      expect(await pendingCount(a)).toBe(0);
    };
    await stillMine();
    expect(await syncOnce(a, remote, SPACE)).toMatchObject({ pushed: 0, refused: 0, pulled: 0 });
    await stillMine();

    // A strictly newer copy still replaces its record, and takes only that one off the list.
    await b.days.update('d1', { name: 'theirs, newer', updatedAt: 30 });
    await syncOnce(b, remote, SPACE);
    expect((await syncOnce(a, remote, SPACE)).pulled).toBe(1);
    expect((await a.days.get('d1'))?.name).toBe('theirs, newer');
    expect((await a.days.get('d2'))?.name).toBe('mine');
    expect(await refusedList(a)).toEqual([['d2', 'too large']]);
  });

  it('a refused edit survives a first load that kept its pages aside', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('p1', 'block', 10));
    await a.days.add(day('d1', 'p1', 'v1', 10));
    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await a.days.update('d1', { name: 'mine', notes: tooLarge, updatedAt: 20 });
    await syncOnce(a, remote, SPACE);
    await b.days.update('d1', { name: 'theirs', updatedAt: 20 });
    await syncOnce(b, remote, SPACE);
    // With no cursor the next sync is a first load, staged since this phone has a program.
    await a.settings.delete(`sync.cursor:${SPACE}`);
    const stage = vi.spyOn(a, 'stage');
    await syncSpace(a, remote, SPACE);
    expect(stage).toHaveBeenCalled();
    expect(await a.loadingNow()).toBeUndefined();
    expect((await a.days.get('d1'))?.name).toBe('mine');
    expect(await refusedList(a)).toEqual([['d1', 'too large']]);
  });

  it('a change dated ahead (a phone clock running fast) takes the server time on both phones', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('p1', 'fast clock', Date.now() + 3 * 3600_000));
    await syncOnce(a, remote, SPACE);
    const stored = (await a.programs.get('p1'))!;
    expect(stored.name).toBe('fast clock');
    expect(stored.updatedAt).toBeLessThanOrEqual(Date.now());
    expect(await pendingCount(a)).toBe(0);
    await syncOnce(b, remote, SPACE);
    expect(await b.programs.get('p1')).toEqual(stored);
    // So a later edit from a phone with the right time still wins.
    await b.programs.update('p1', { name: 'later edit', updatedAt: Date.now() + 1 });
    await syncOnce(b, remote, SPACE);
    await syncOnce(a, remote, SPACE);
    expect((await a.programs.get('p1'))?.name).toBe('later edit');
  });

  it('keeps an edit made while a push is in flight', async () => {
    const a = fresh();
    await a.programs.add(program('p1', 'v1', 10));
    remote.onPush = async () => {
      remote.onPush = undefined;
      await a.programs.update('p1', { name: 'v2', updatedAt: 20 });
    };
    await syncOnce(a, remote, SPACE);
    expect((await a.programs.get('p1'))?.name).toBe('v2');
    expect(await pendingCount(a)).toBe(1);
    await syncOnce(a, remote, SPACE);
    expect(await pendingCount(a)).toBe(0);
    const b = fresh();
    await syncOnce(b, remote, SPACE);
    expect((await b.programs.get('p1'))?.name).toBe('v2');
  });

  it('does not let a pull overwrite a newer unpushed edit', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('p1', 'v1', 10));
    await syncOnce(a, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await a.programs.update('p1', { name: 'a', updatedAt: 20 });
    await syncOnce(a, remote, SPACE);
    await b.programs.update('p1', { name: 'b', updatedAt: 30 });
    await syncOnce(b, remote, SPACE);
    expect((await b.programs.get('p1'))?.name).toBe('b');
    await syncOnce(a, remote, SPACE);
    expect((await a.programs.get('p1'))?.name).toBe('b');
  });

  it('pages through large pulls and spreads soft deletes', async () => {
    const a = fresh();
    for (let i = 0; i < 7; i++) await a.days.add(day(`d${i}`, 'p1', `day ${i}`, 10));
    await syncOnce(a, remote, SPACE);
    remote.pageSize = 3;
    const b = fresh();
    await syncOnce(b, remote, SPACE);
    expect(await b.days.count()).toBe(7);
    await a.days.update('d3', { deletedAt: 60, updatedAt: 60 });
    await syncOnce(a, remote, SPACE);
    const r = await syncOnce(b, remote, SPACE);
    expect(r.pulled).toBe(1);
    expect((await b.days.get('d3'))?.deletedAt).toBe(60);
  });

  it("a client's edits to the trainer's days are dropped and replaced by the trainer's version, while its logs go up", async () => {
    const trainer = fresh();
    const client = fresh();
    const clientRemote = new SteeredRemote(server.remote(await server.newClient(inviteCode), SPACE));
    await trainer.programs.add(program('p1', "trainer's name", 10));
    await trainer.days.add(day('d1', 'p1', "trainer's day", 10));
    await syncOnce(trainer, remote, SPACE);
    await syncOnce(client, clientRemote, SPACE);
    // Somehow (an old build, a bug) the client edited a day and logged a set.
    await client.days.update('d1', { name: 'client rename', updatedAt: 20 });
    await client.setLogs.add({ id: 'l1', programId: 'p1', exerciseId: 'e1', setPlanId: 's1', week: 1, date: 1, createdAt: 1, updatedAt: 30, done: true });
    const pushed: string[] = [];
    clientRemote.onPush = (rows) => void pushed.push(...rows.map((r) => r.kind));
    await syncOnce(client, clientRemote, SPACE, { writable: CLIENT_WRITABLE });
    // Days go up (a client keeps one-off workouts' days), and the server sends the trainer's back.
    expect(pushed).toEqual(['days', 'setLogs']);
    expect((await client.days.get('d1'))?.name).toBe("trainer's day");
    expect(await pendingCount(client)).toBe(0);
  });

  it("a phone already in use keeps its cursor (the old settings key) and doesn't pull the space again", async () => {
    const a = fresh();
    for (let i = 0; i < 3; i++) await a.programs.add(program(`p${i}`, `block ${i}`, 10));
    await syncOnce(a, remote, SPACE);
    // A phone from before the update: its records and its cursor, under the key it always used.
    const b = fresh();
    for (const p of await a.programs.toArray()) await b.syncWrite(() => b.programs.put(p));
    const cursor = (await a.settings.get(`sync.cursor:${SPACE}`))!.value;
    await b.settings.put({ key: `sync.cursor:${SPACE}`, value: cursor });
    remote.pulled.length = 0; // only what b pulls
    const r = await syncOnce(b, remote, SPACE);
    expect(remote.pulled).toEqual([]);
    expect(r.pulled).toBe(0);
    // Without it, the whole space comes down again.
    await b.settings.delete(`sync.cursor:${SPACE}`);
    await syncOnce(b, remote, SPACE);
    expect(remote.pulled.map((row) => row.id).sort()).toEqual(['p0', 'p1', 'p2']);
  });

  it('can rebuild a device from the space', async () => {
    const a = fresh();
    const b = fresh();
    await a.programs.add(program('shared', 'shared', 10));
    await syncOnce(a, remote, SPACE);
    await b.programs.add(program('local-only', 'seed', 5));
    await clearSpace(b);
    await syncOnce(b, remote, SPACE);
    expect((await b.programs.toArray()).map((p) => p.id)).toEqual(['shared']);
  });

  it('two devices generate the same planned sets, and a set logged on one moves the other', async () => {
    // Device A is the app's own database, using the real repo functions.
    await appDb.delete();
    await appDb.open();
    const pid = await createFromTemplate(TEST_TEMPLATE, 'current program');
    await syncOnce(appDb, remote, SPACE);

    const b = fresh();
    await syncOnce(b, remote, SPACE);
    const full = (await loadProgram(pid))!;
    expect(await b.setPlans.count()).toBe(await appDb.setPlans.count());

    // Both devices edit the squat's sets, then regenerate: same plan ids, so no duplicates.
    const squat = full.exercises.find((e) => e.name === 'dumbbell back squat')!;
    await updateExercise(squat.id, { ...squat, defaultSets: 4 });
    const bSquat = (await b.exercises.get(squat.id))!;
    await b.exercises.put({ ...bSquat, defaultSets: 4, updatedAt: bSquat.updatedAt + 1 });
    // b mimics A's regenerate output for its new sets
    for (let w = 1; w <= 6; w++) {
      const src = (await appDb.setPlans.get(`${squat.id}:w${w}:s4`))!;
      await b.setPlans.put({ ...src, updatedAt: src.updatedAt + 5 });
    }
    await syncOnce(appDb, remote, SPACE);
    await syncOnce(b, remote, SPACE);
    await syncOnce(appDb, remote, SPACE);
    const plansA = (await appDb.setPlans.where('exerciseId').equals(squat.id).toArray()).filter((p) => !p.deletedAt);
    expect(plansA).toHaveLength(24);

    // She logs all of week 1 at the top of the range on her phone (device B).
    const week1 = plansA.filter((p) => p.week === 1);
    for (const p of week1) {
      await b.setLogs.put({ id: `log-${p.id}`, programId: pid, exerciseId: squat.id, setPlanId: p.id, week: 1, date: 1, createdAt: 1, updatedAt: Date.now(), actualWeight: 65, actualReps: 12, done: true });
    }
    await syncOnce(b, remote, SPACE);
    const r = await syncOnce(appDb, remote, SPACE);
    expect([...r.changedPrograms]).toEqual([pid]);
    for (const p of r.changedPrograms) await regenerate(p);
    const after = (await loadProgram(pid))!;
    expect(after.plans.find((p) => p.exerciseId === squat.id && p.week === 2)?.goalWeight).toBe(70);

    // Logging on A as well: the same set logged twice shows once.
    await logSet(week1[0]!.id, { weight: 65, reps: 11 });
    expect((await loadProgram(pid))!.logs.filter((l) => l.setPlanId === week1[0]!.id)).toHaveLength(1);
  });
});

describe('a page of mixed kinds', () => {
  const note = (id: string, text: string, updatedAt: number): NoteReply => ({ id, programId: 'p1', exerciseId: 'e1', week: 1, text, createdAt: 1, updatedAt });
  /** Two programs, three days and two note replies, on the server and on the phone returned. */
  const seeded = async () => {
    const a = fresh();
    await a.programs.bulkAdd([program('p1', 'v1', 10), program('p2', 'v1', 10)]);
    await a.days.bulkAdd([day('d1', 'p1', 'v1', 10), day('d2', 'p1', 'v1', 10), day('d3', 'p1', 'v1', 10)]);
    await a.noteReplies.bulkAdd([note('n1', 'v1', 10), note('n2', 'v1', 10)]);
    await syncOnce(a, remote, SPACE);
    const b = fresh();
    await syncOnce(b, remote, SPACE);
    return { a, b };
  };
  const rename = async (d: LiftDB, ids: string[], name: string, updatedAt: number) => {
    for (const id of ids) {
      if (id.startsWith('p')) await d.programs.update(id, { name, updatedAt });
      else if (id.startsWith('d')) await d.days.update(id, { name, updatedAt });
      else await d.noteReplies.update(id, { text: name, updatedAt });
    }
  };
  /** Each record's name (a reply's text), and `*` if it's waiting to be pushed. */
  const names = async (d: LiftDB) =>
    Object.fromEntries([
      ...(await d.programs.toArray()).map((r) => [r.id, r.name + ('dirty' in r ? '*' : '')]),
      ...(await d.days.toArray()).map((r) => [r.id, r.name + ('dirty' in r ? '*' : '')]),
      ...(await d.noteReplies.toArray()).map((r) => [r.id, r.text + ('dirty' in r ? '*' : '')]),
    ]) as Record<string, string>;
  /** The pages pulled from here on, as sorted ids. */
  const pages = () => {
    const seen: string[][] = [];
    remote.onPull = (rows) => void (rows.length && seen.push(rows.map((r) => r.id).sort()));
    return seen;
  };

  it('stores new and changed records clean', async () => {
    const { a, b } = await seeded();
    expect(await pendingCount(b)).toBe(0); // all of them new here
    await rename(a, ['p1', 'd1', 'n1'], 'v2', 20);
    await a.days.add(day('d4', 'p1', 'v2', 20));
    await syncOnce(a, remote, SPACE);
    const seen = pages();
    const r = await syncOnce(b, remote, SPACE);
    expect(seen).toEqual([['d1', 'd4', 'n1', 'p1']]);
    expect(r.pulled).toBe(4);
    expect(await names(b)).toEqual({ p1: 'v2', p2: 'v1', d1: 'v2', d2: 'v1', d3: 'v1', d4: 'v2', n1: 'v2', n2: 'v1' });
  });

  it('keeps each unpushed edit at least as new, and replaces an older one', async () => {
    const { a, b } = await seeded();
    const all = ['p1', 'p2', 'd1', 'd2', 'd3', 'n1', 'n2'];
    await rename(a, all, 'theirs', 20);
    await syncOnce(a, remote, SPACE);
    remote.onPull = async (rows) => {
      remote.onPull = undefined;
      expect(rows.map((r) => r.id).sort()).toEqual([...all].sort());
      await rename(b, ['p1', 'n1'], 'mine, newer', 30);
      await rename(b, ['d1'], 'mine, as new', 20);
      await rename(b, ['p2', 'd2'], 'mine, older', 15);
    };
    const r = await syncOnce(b, remote, SPACE);
    expect(r.pulled).toBe(4);
    expect(await names(b)).toEqual({ p1: 'mine, newer*', n1: 'mine, newer*', d1: 'mine, as new*', p2: 'theirs', d2: 'theirs', d3: 'theirs', n2: 'theirs' });
  });

  it("skips this phone's own pushes coming back", async () => {
    const { a, b } = await seeded();
    await rename(a, ['d3'], 'theirs', 20);
    await syncOnce(a, remote, SPACE);
    await rename(b, ['p1', 'd1', 'd2', 'n1'], 'mine', 20);
    // New here, so its keys are still in the order they were written; p2 has nothing else going on.
    await b.days.add(day('d4', 'p2', 'mine', 20));
    const seen = pages();
    const r = await syncOnce(b, remote, SPACE);
    expect(seen).toEqual([['d1', 'd2', 'd3', 'd4', 'n1', 'p1']]);
    expect(r).toMatchObject({ pushed: 5, pulled: 1 });
    expect([...r.changedPrograms]).toEqual(['p1']);
    expect(await names(b)).toEqual({ p1: 'mine', p2: 'v1', d1: 'mine', d2: 'mine', d3: 'theirs', d4: 'mine', n1: 'mine', n2: 'v1' });
  });

  it('in a catch-up, passes over the known kinds already here and stores the rest', async () => {
    const a = fresh();
    await a.programs.bulkAdd([program('p1', 'v1', 10), program('p2', 'v1', 10)]);
    await a.days.add(day('d1', 'p1', 'v1', 10));
    await a.noteReplies.bulkAdd([note('n1', 'v1', 10), note('n2', 'v1', 10)]);
    await syncOnce(a, remote, SPACE);
    const b = fresh();
    await replicate(b, { ...spaceRecordSet(SPACE), kinds: RECORD_KINDS.filter((k) => k !== 'noteReplies') }, remote);
    // Differing from the server's without being edits, so only "already here" keeps them.
    await b.syncWrite(async () => rename(b, ['p1', 'd1'], 'as it was here', 10));
    // Changed since that sync, so past where its cursor was.
    await rename(a, ['p2'], 'v2', 20);
    await syncOnce(a, remote, SPACE);
    const seen = pages();
    const r = await syncOnce(b, remote, SPACE);
    expect(seen).toEqual([['d1', 'n1', 'n2', 'p1', 'p2']]);
    expect(r.pulled).toBe(3);
    expect(await names(b)).toEqual({ p1: 'as it was here', d1: 'as it was here', p2: 'v2', n1: 'v1', n2: 'v1' });
  });

  it('a newer copy clears the refused records it replaces, and only those', async () => {
    const { a, b } = await seeded();
    const huge = { notes: 'x'.repeat(100_001), updatedAt: 20 };
    for (const id of ['p1', 'p2']) await b.programs.update(id, huge);
    for (const id of ['d1', 'd2']) await b.days.update(id, huge);
    await syncOnce(b, remote, SPACE);
    const refused = async () => (await refusedRecords(b)).map((x) => x.id).sort();
    expect(await refused()).toEqual(['d1', 'd2', 'p1', 'p2']);
    await rename(a, ['p1', 'd1', 'n1'], 'v3', 30);
    await syncOnce(a, remote, SPACE);
    const seen = pages();
    await syncOnce(b, remote, SPACE);
    expect(seen).toEqual([['d1', 'n1', 'p1']]);
    expect(await refused()).toEqual(['d2', 'p2']);
  });

  it("an older page written late doesn't undo what another tab pulled meanwhile", async () => {
    // Two tabs with nothing to keep them apart: no Web Locks, or one opened before the app took one.
    const { a, b } = await seeded();
    const tab = new LiftDB(b.name);
    // One tab reads p1's second version, is slow to write it, and then loses its connection.
    await rename(a, ['p1'], 'v2', 20);
    await syncOnce(a, remote, SPACE);
    let write!: () => void;
    const held = new Promise<void>((r) => (write = r));
    const slow = new SteeredRemote(remote);
    slow.onPull = async () => {
      if (slow.pulled.length > 1) throw new Error('offline');
      await held;
    };
    const late = syncOnce(b, slow, SPACE);
    await vi.waitFor(() => expect(slow.pulled).toHaveLength(1));
    // The other reads its third, and is asking for its next page when that write happens.
    await rename(a, ['p1'], 'v3', 30);
    await syncOnce(a, remote, SPACE);
    const ahead = new SteeredRemote(remote);
    let page = 0;
    ahead.onPull = async () => {
      if (++page === 1) {
        await rename(a, ['d1'], 'v2', 30);
        await syncOnce(a, remote, SPACE);
      } else if (page === 2) {
        write();
        await expect(late).rejects.toThrow('offline');
      }
    };
    await syncOnce(tab, ahead, SPACE);
    // Another sync brings only what's past the cursor.
    await syncOnce(tab, remote, SPACE);
    expect(await names(b)).toMatchObject({ p1: 'v3', d1: 'v2' });
    tab.close();
  });

  it('saves a page and its cursor together, or neither', async () => {
    const { a, b } = await seeded();
    // Programs, days and replies in that order, so the failure is with one kind already written.
    await rename(a, ['p1'], 'v2', 20);
    await syncOnce(a, remote, SPACE);
    await rename(a, ['d1'], 'v2', 20);
    await syncOnce(a, remote, SPACE);
    await rename(a, ['n1'], 'v2', 20);
    await syncOnce(a, remote, SPACE);
    const before = await names(b);
    const cursor = () => b.settings.get(`sync.cursor:${SPACE}`);
    const at = await cursor();
    const fail = () => {
      throw new Error('disk full');
    };
    b.days.hook('updating', fail);
    await expect(syncOnce(b, remote, SPACE)).rejects.toThrow('disk full');
    expect(await names(b)).toEqual(before);
    expect(await cursor()).toEqual(at);
    b.days.hook('updating').unsubscribe(fail);
    // The cursor's own write failing takes the page with it.
    b.settings.hook('updating', fail);
    await expect(syncOnce(b, remote, SPACE)).rejects.toThrow('disk full');
    expect(await names(b)).toEqual(before);
    expect(await cursor()).toEqual(at);
    b.settings.hook('updating').unsubscribe(fail);
    expect((await syncOnce(b, remote, SPACE)).pulled).toBe(3);
    expect(await names(b)).toMatchObject({ p1: 'v2', d1: 'v2', n1: 'v2' });
  });
});

describe('a kind added in an update', () => {
  // Note replies, the newest kind (and the trainer's to write, as here).
  const note = (id: string, text: string, updatedAt: number): NoteReply => ({ id, programId: 'p1', exerciseId: 'e1', week: 1, text, createdAt: 1, updatedAt });
  /** The app before note replies: the same space, one kind fewer. */
  const OLD_KINDS = RECORD_KINDS.filter((k) => k !== 'noteReplies');
  const oldSync = (d: LiftDB, r: SteeredRemote<RecordKind> = remote) => replicate(d, { ...spaceRecordSet(SPACE), kinds: OLD_KINDS }, r);

  it("comes down after the update, though the old app's cursor had passed it", async () => {
    const a = fresh();
    await a.programs.add(program('p1', 'block', 10));
    await a.noteReplies.add(note('n1', 'brace', 10));
    await syncOnce(a, remote, SPACE);
    await a.programs.add(program('p2', 'later', 10)); // after the note, so the old app's cursor passes it
    await syncOnce(a, remote, SPACE);

    const b = fresh();
    await oldSync(b);
    expect((await b.programs.toArray()).map((p) => p.id).sort()).toEqual(['p1', 'p2']);
    expect(await b.noteReplies.count()).toBe(0);
    // Updated: only the note is new here, so only it is stored.
    const r = await syncOnce(b, remote, SPACE);
    expect(r.pulled).toBe(1);
    expect(await b.noteReplies.get('n1')).toEqual(note('n1', 'brace', 10));
    // Caught up: the next sync pulls nothing.
    remote.pulled.length = 0;
    await syncOnce(b, remote, SPACE);
    expect(remote.pulled).toEqual([]);
  });

  it("the old app isn't stuck behind a page of kinds it doesn't know", async () => {
    const a = fresh();
    for (let i = 0; i < 3; i++) await a.noteReplies.add(note(`n${i}`, 'cue', 10));
    await syncOnce(a, remote, SPACE);
    await a.programs.add(program('p1', 'after the notes', 20));
    await syncOnce(a, remote, SPACE);
    const b = fresh();
    const paged = new SteeredRemote(remote);
    paged.pageSize = 2;
    await oldSync(b, paged);
    expect(await b.programs.get('p1')).toBeDefined();
  });

  it('a catch-up cut short carries on where it stopped', async () => {
    const a = fresh();
    await a.programs.add(program('p1', 'block', 10));
    for (let i = 0; i < 4; i++) await a.noteReplies.add(note(`n${i}`, 'cue', 10));
    await syncOnce(a, remote, SPACE);
    const b = fresh();
    await oldSync(b);
    // Updated, but the connection drops after the first page (the program, then a note).
    let pages = 0;
    const dropping: Remote<RecordKind> = {
      push: (rows) => remote.push(rows),
      pull: async (after, _limit, kinds) => {
        if (++pages > 1) throw new Error('offline');
        return remote.pull(after, 2, kinds);
      },
    };
    await expect(syncOnce(b, dropping, SPACE)).rejects.toThrow('offline');
    expect(await b.noteReplies.count()).toBe(1);
    // A program here that differs from the server's without being an edit: a resumed catch-up
    // that forgot programs were already here would replace it.
    await b.syncWrite(() => b.programs.update('p1', { name: 'as it was here' }));
    const r = await syncOnce(b, remote, SPACE);
    expect(r.pulled).toBe(3);
    expect(await b.noteReplies.count()).toBe(4);
    expect((await b.programs.get('p1'))?.name).toBe('as it was here');
  });

  it('a phone from before kinds were stored with the cursor catches up once, keeping its unpushed and refused records', async () => {
    const a = fresh();
    await a.programs.add(program('p1', 'block', 10));
    await a.days.add(day('big', 'p1', 'small', 10));
    await a.noteReplies.add(note('n1', 'brace', 10));
    await syncOnce(a, remote, SPACE);

    const b = fresh();
    await oldSync(b);
    // An edit the server refuses: it stays here as it is.
    await b.days.update('big', { name: 'huge', notes: 'x'.repeat(100_001), updatedAt: 20 });
    await oldSync(b);
    expect((await refusedRecords(b)).map((x) => x.id)).toEqual(['big']);
    // The old app stored a bare revision.
    const { rev } = JSON.parse((await b.settings.get(`sync.cursor:${SPACE}`))!.value) as { rev: number };
    await b.settings.put({ key: `sync.cursor:${SPACE}`, value: String(rev) });
    // An edit made while the push is in flight, so it's still unpushed when the pull runs.
    await b.programs.update('p1', { name: 'mine, first', updatedAt: 30 });
    remote.onPush = async () => {
      remote.onPush = undefined;
      await b.programs.update('p1', { name: 'mine', updatedAt: 40 });
    };

    const r = await syncOnce(b, remote, SPACE);
    expect(r.pulled).toBe(1);
    expect(await b.noteReplies.get('n1')).toEqual(note('n1', 'brace', 10));
    expect((await b.programs.get('p1'))?.name).toBe('mine');
    expect(await pendingCount(b)).toBe(1);
    expect((await b.days.get('big'))?.name).toBe('huge');
    expect((await refusedRecords(b)).map((x) => x.id)).toEqual(['big']);
    // Once: the next sync starts from where this one ended.
    remote.pulled.length = 0;
    await syncOnce(b, remote, SPACE);
    expect(remote.pulled.map((row) => row.id)).toEqual(['p1']); // its own push coming back
  });
});

/** Runs `fn`, then fails if any promise was rejected with nobody to hear it. */
async function noUnhandledRejection(fn: () => Promise<void>): Promise<void> {
  const seen: unknown[] = [];
  const hear = (e: unknown) => seen.push(e);
  process.on('unhandledRejection', hear);
  try {
    await fn();
    await new Promise((r) => setTimeout(r, 50));
  } finally {
    process.off('unhandledRejection', hear);
  }
  expect(seen).toEqual([]);
}

describe('asking for pages early', () => {
  /** Seven days on the server, pulled three at a time. */
  async function sevenDays(): Promise<SteeredRemote<RecordKind>> {
    const a = fresh();
    for (let i = 0; i < 7; i++) await a.days.add(day(`d${i}`, 'p1', `day ${i}`, 10));
    await syncOnce(a, remote, SPACE);
    const paged = new SteeredRemote(remote);
    paged.pageSize = 3;
    return paged;
  }

  it('asks for the next page while it writes this one', async () => {
    const paged = await sevenDays();
    const b = fresh();
    const cursorWhenAsked: (string | undefined)[] = [];
    const watching: Remote<RecordKind> = {
      push: (rows) => paged.push(rows),
      pull: async (after, limit, kinds) => {
        cursorWhenAsked.push((await b.settings.get(`sync.cursor:${SPACE}`))?.value);
        return paged.pull(after, limit, kinds);
      },
    };
    await syncOnce(b, watching, SPACE);
    expect(await b.days.count()).toBe(7);
    // Page 2 was asked for before page 1 was stored.
    expect(cursorWhenAsked[1]).toBeUndefined();
  });

  it('a next page that fails fails the sync, as one asked for later would', async () => {
    const paged = await sevenDays();
    const b = fresh();
    let pages = 0;
    const dropping: Remote<RecordKind> = {
      push: (rows) => paged.push(rows),
      pull: (after, limit, kinds) => (++pages > 1 ? Promise.reject(new Error('offline')) : paged.pull(after, limit, kinds)),
    };
    await noUnhandledRejection(async () => {
      await expect(syncOnce(b, dropping, SPACE)).rejects.toThrow('offline');
    });
    // The page that came is stored, and the next sync goes on from it.
    expect(await b.days.count()).toBe(3);
    const r = await syncOnce(b, paged, SPACE);
    expect(r.pulled).toBe(4);
  });

  it('a page that fails to be written fails the sync, and the next page failing too goes unheard', async () => {
    const paged = await sevenDays();
    const b = fresh();
    let pages = 0;
    const dropping: Remote<RecordKind> = {
      push: (rows) => paged.push(rows),
      pull: async (after, limit, kinds) => {
        if (++pages === 1) return paged.pull(after, limit, kinds);
        await new Promise((r) => setTimeout(r, 10));
        throw new Error('offline');
      },
    };
    const write = b.syncWrite.bind(b);
    b.syncWrite = () => Promise.reject(new Error('disk full'));
    await noUnhandledRejection(async () => {
      await expect(syncOnce(b, dropping, SPACE)).rejects.toThrow('disk full');
    });
    b.syncWrite = write;
    expect(await b.days.count()).toBe(0);
  });

  describe('the first page, asked for before the sync', () => {
    /** Counts the pulls that reach the server. */
    const counting = () => {
      const r = new SteeredRemote(remote);
      let asked = 0;
      const counted: Remote<RecordKind> & { asked: () => number } = {
        push: (rows) => r.push(rows),
        pull: (after, limit, kinds) => {
          asked++;
          return r.pull(after, limit, kinds);
        },
        asked: () => asked,
      };
      return counted;
    };

    it('is the page the sync stores', async () => {
      const a = fresh();
      const b = fresh();
      await a.programs.add(program('p1', 'block', 10));
      await syncOnce(a, remote, SPACE);
      await syncOnce(b, remote, SPACE);
      await a.programs.add(program('p2', 'next block', 20));
      await syncOnce(a, remote, SPACE);
      const server = counting();
      const early = await withFirstPage(b, spaceRecordSet(SPACE), server);
      expect(server.asked()).toBe(1);
      const r = await syncOnce(b, early, SPACE);
      expect(r.pulled).toBe(1);
      expect((await b.programs.get('p2'))?.name).toBe('next block');
      // The early page, then the empty one that ends the pull.
      expect(server.asked()).toBe(2);
    });

    it('is thrown away when something went up first: it may be older than what was pushed', async () => {
      const a = fresh();
      const b = fresh();
      await a.programs.add(program('p1', 'v1', 10));
      await syncOnce(a, remote, SPACE);
      await syncOnce(b, remote, SPACE);
      await a.programs.update('p1', { name: 'from a', updatedAt: 20 });
      await syncOnce(a, remote, SPACE);
      // Edited here, newer than a's: it goes up and wins, so a's copy in the early page is stale.
      await b.programs.update('p1', { name: 'mine', updatedAt: 30 });
      const early = await withFirstPage(b, spaceRecordSet(SPACE), remote);
      const r = await syncOnce(b, early, SPACE);
      expect(r.pulled).toBe(0);
      expect(r.changedPrograms.size).toBe(0);
      expect((await b.programs.get('p1'))?.name).toBe('mine');
    });

    it("is thrown away when the pull starts somewhere else (the space's records were cleared)", async () => {
      const a = fresh();
      const b = fresh();
      await a.programs.add(program('p1', 'block', 10));
      await syncOnce(a, remote, SPACE);
      await syncOnce(b, remote, SPACE);
      const early = await withFirstPage(b, spaceRecordSet(SPACE), remote);
      await clearSpace(b);
      await syncOnce(b, early, SPACE);
      expect((await b.programs.get('p1'))?.name).toBe('block');
    });

    it('that fails fails the sync that uses it, and goes unheard if none does', async () => {
      const b = fresh();
      const down: Remote<RecordKind> = { push: () => Promise.reject(new Error('offline')), pull: () => Promise.reject(new Error('offline')) };
      await noUnhandledRejection(async () => {
        await expect(syncOnce(b, await withFirstPage(b, spaceRecordSet(SPACE), down), SPACE)).rejects.toThrow('offline');
        await withFirstPage(b, spaceRecordSet(SPACE), down);
      });
    });
  });
});
