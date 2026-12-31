import { SpaceChanged, db, getSetting, type RecordKind } from '../../src/db/db';
import { applyRestore, localLookup, previewRestore } from '../../src/db/backup';
import { undoable, type Undo } from '../../src/db/undo';
import { regenerate } from '../../src/db/repo';
import { restoreTarget } from '../../src/domain/backup';
import type { BaseRecord, Day, Exercise, Program } from '../../src/domain/types';
import { cursorKey, syncSpace } from '../../src/sync/engine';
import type { Remote, RemoteRow } from '../../src/sync/replicator';
import { spaceLifecycle } from '../../src/sync/spaceLifecycle';
import type { SpaceServer } from '../../src/sync/spaceServer';
import { getSyncStatus, type SpaceInfo } from '../../src/sync/status';

const A: SpaceInfo = { id: 'A', name: 'personal', personal: true, role: 'trainer', members: 1 };
const B: SpaceInfo = { ...A, id: 'B', name: 'shared', personal: false, members: 2 };
const removed: string[] = [];
async function remove(id: string) {
  removed.push(id);
}
let leaving: Promise<void> | undefined;
const server: SpaceServer = {
  deleteSpace: remove,
  async departSpace() { throw Error('unexpected departure'); },
  async leaveSpace(id) { await leaving; await remove(id); },
  async mySpaces() { return [A, B].filter(s => !removed.includes(s.id)); },
  async createSpace() { throw Error('unexpected create'); },
  async joinSpace() { throw Error('unexpected join'); },
  async newInviteCode() { throw Error('unexpected invite'); },
  async removeClient() { throw Error('unexpected removal'); },
  async myAccountType() { return 'trainer'; },
  async setAccountType() { return 'trainer'; },
};
const life = spaceLifecycle(db, server);
const base = { createdAt: 1, updatedAt: 1 };
const program = (id: string): Program => ({ ...base, id, name: id, weeks: 1, notes: '', isTemplate: false });
const day: Day = { ...base, id: 'day', programId: 'shared', name: 'day', type: 'strength', order: 1 };
const exercise: Exercise = {
  ...base, id: 'lift', programId: 'shared', dayId: day.id, name: 'lift', order: 1,
  metric: 'reps_only', repRange: '8-12', defaultSets: 1, restSeconds: 60,
  progression: { type: 'none', increment: 0, unit: 'lb' }, weekSetCounts: {}, activeFromWeek: 1,
};
const row = (kind: RecordKind, data: BaseRecord, rev: number): RemoteRow<RecordKind> =>
  ({ kind, data, id: data.id, updated_at: data.updatedAt, rev });
const shared = [row('programs', program('shared'), 1)];
const structure = [...shared, row('days', day, 2), row('exercises', exercise, 3)];

const sent: string[] = [];
function run(space: string, pull: Remote<RecordKind>['pull']) {
  return syncSpace(db, {
    pull,
    async push(rows) {
      for (const r of rows) sent.push([space, r.kind, r.id].join('/'));
      return [];
    },
  }, space, {
    async settle(result) {
      for (const id of result.changedPrograms) await regenerate(id);
    },
  });
}

// Resolve start only after the chosen pull begins. A second pull can start before
// page one commits, so the Playwright side also waits for its persisted cursor.
let release: () => void;
let pending: Promise<void>;
async function start(space: 'A' | 'B', role: SpaceInfo['role'] = 'trainer', pause: 'first' | 'structure' | 'end' = 'first') {
  await life.switchTo(space === 'A' ? A : { ...B, role });
  let reached!: () => void;
  const ready = new Promise<void>(r => { reached = r; });
  const gate = new Promise<void>(r => { release = r; });
  pending = run(space, async after => {
    if (!after && pause !== 'first') return pause === 'structure' ? structure : shared;
    reached();
    await gate;
    return space === 'B' && !after ? shared : [];
  });
  await Promise.race([ready, pending.then(() => { throw Error('pull never reached'); })]);
}
async function resume() {
  release();
  await pending.catch(ignoreStale);
}
async function state() {
  async function rev(id: string) {
    const value = await getSetting(cursorKey(id), db);
    return value ? JSON.parse(value).rev : null;
  }
  return {
    shown: (await life.shown())?.id ?? null, loading: (await db.loadingNow())?.space ?? null,
    A: await rev('A'), B: await rev('B'), programs: await db.programs.toCollection().primaryKeys(),
    plans: await db.setPlans.toCollection().primaryKeys(), staged: await db.staged.count(), sent: [...sent],
  };
}
async function load(space: 'A' | 'B', role: SpaceInfo['role'] = 'trainer') {
  await life.switchTo(space === 'A' ? A : { ...B, role });
  await run(space, async after => space === 'B' && !after ? shared : []);
}
let plan: ReturnType<typeof previewRestore>;
async function preview() {
  await load('A');
  if (!restoreTarget(A, { syncOn: true, shown: getSyncStatus().space }).ok) throw Error('invalid preview');
  plan = previewRestore(await localLookup(db, A), { records: { programs: [program('private')] } }, {});
  return plan.put.length;
}
function ignoreStale(error: unknown) {
  if (!(error instanceof SpaceChanged)) throw error;
}
async function confirm() {
  if (restoreTarget(A, { syncOn: true, shown: getSyncStatus().space }).ok) await applyRestore(plan).catch(ignoreStale);
}
async function holdPush() {
  await load('B');
  await db.programs.put(program('pending'));
  let reached!: () => void;
  const ready = new Promise<void>(r => { reached = r; });
  const gate = new Promise<void>(r => { release = r; });
  pending = syncSpace(db, {
    async push(rows) {
      for (const r of rows) sent.push(['B', r.kind, r.id].join('/'));
      reached();
      await gate;
      return [row('programs', { ...program('pending'), updatedAt: 2 }, 2)];
    },
    async pull() { throw Error('stale push must not continue to pull'); },
  }, 'B');
  await Promise.race([ready, pending.then(() => { throw Error('push never reached'); })]);
}
/** As a client in B with nothing waiting, asks to leave; the server doesn't answer until resume. */
async function holdLeave() {
  await life.switchTo({ ...B, role: 'client' });
  await run('B', async after => after ? [] : shared);
  leaving = new Promise<void>(r => { release = r; });
  pending = life.leave();
  while (!(await db.loadingNow())) await new Promise(r => setTimeout(r, 5));
}
/** Logs a set to the shown space; the error's name if it's refused. */
async function log(id: string) {
  return db.setLogs.put({ ...base, id, programId: 'shared', exerciseId: 'lift', setPlanId: 'lift:w1:s1', week: 1, date: 1, done: true }).catch((e: Error) => e.name);
}
let undoRestore: Undo;
async function restoreExisting() {
  await load('A');
  await db.programs.put(program('secret'));
  const updated = { ...program('secret'), updatedAt: 2, name: 'restored' };
  const preview = previewRestore(await localLookup(db, A), { records: { programs: [updated] } }, {});
  const result = await undoable(() => applyRestore(preview));
  if (result.value !== 1) throw Error('restore did not update the program');
  undoRestore = result.undo;
  await load('A');
}
const harness = {
  restoreExisting,
  async undo() { await undoRestore().catch(ignoreStale); },
  async restoredName() { return (await db.programs.get('secret'))?.name; },
  holdPush, holdLeave, log,
  async logs() { return db.setLogs.toCollection().primaryKeys(); },
  async edit() { await db.programs.put(program('pending')); },
  async pendingRow() { return db.recordTable('programs').get('pending'); },
  state, start, resume, load, preview, confirm,
  async clear(action: 'deleteShown' | 'leave' | 'forget') { await life[action](); },
  async retry() {
    const shown = await life.settle(removed.length ? await server.mySpaces() : [A]);
    if (shown?.id !== A.id) throw Error('expected personal space');
    await run(A.id, async () => []);
  },
};
declare global {
  interface Window { s4: typeof harness }
}
window.s4 = harness;
