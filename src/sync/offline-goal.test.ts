import 'fake-indexeddb/auto';
import { afterAll, afterEach, beforeAll, expect, it, vi } from 'vitest';
import { ACTIVE_PROGRAM, LiftDB, db, RECORD_KINDS, restoredGoalKey, SHOWN_SPACE, withoutSyncMark } from '../db/db';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { getActiveProgramId, logSet, migrateActiveSetting, regenerate } from '../db/repo';
import { CLIENT_WRITABLE, syncOnce, syncSpace, pendingCount, cursorKey, spaceRecordSet } from './engine';
import { applyRestore, localLookup, previewRestore } from '../db/backup';
import { phoneSnapshot } from './backup';
import { claimAccount, sendKept, spaceLifecycle } from './spaceLifecycle';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS, asUser } from './testServer';
import { edit, explicit, type Plan } from './goal-draft/choice';
import { resolve, stagedReviews, sync, type Settle } from './goal-draft/replica';
import { confirmFirst, previewFirst, previewTraining, finishFirst } from './goal-draft/first-load';
import { activate, updatedClient } from './goal-draft/server';
import { GoalConflict, type GoalResolution } from '../db/restoredGoals';
import { syncGoals } from './goal-draft/ordinary';
import { captureGoalSource, goalSpaces } from './goal-draft/account';
import { requireCompatible, UpdateRequired, type GoalRemote } from './goal-draft/protocol';
import type { PushRow } from './replicator';

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
  await activate(server, { web: 2, iphone: 2 });
}, START_TIMEOUT_MS);
afterAll(async () => { await server.pg.close(); });
const peer = new LiftDB('goal-probe-peer');
const check = new LiftDB('goal-probe-observer');
async function resetPhones() {
  vi.restoreAllMocks();
  for (const d of [db, peer, check]) await d.delete();
}
afterEach(resetPhones);

const settlePrograms: Settle = async result => {
  for (const id of result.changedPrograms) await regenerate(id);
};
const plan = async (d: LiftDB, id: string) => withoutSyncMark((await d.setPlans.get(id))!) as Plan;
const push = (data: Plan): PushRow<'setPlans'> => ({ kind: 'setPlans', id: data.id, data, updated_at: data.updatedAt });
const choice = (weight: number) => ({ weight, reps: 5, propagate: false });

it('requires updated clients before activation and rejects a returning old writer after activation', async () => {
  for (const clients of [{ web: 1, iphone: 2 }, { web: 2, iphone: 1 }]) {
    await expect(activate(server, clients)).rejects.toThrow('wait for both clients');
  }
  const { user, slot, space, remote } = await fixture();
  const original = await plan(db, slot);
  const sent = push({ ...original, override: choice(99), updatedAt: original.updatedAt + 1 });
  const legacy = server.remote(user, space);
  await expect(legacy.push([sent])).rejects.toThrow('update required');
  await expect(asUser(server.pg, user, tx => tx.query(
    'select * from public.draft_push_v1($1, $2::jsonb)', [space, JSON.stringify([sent])],
  ))).rejects.toMatchObject({ code: '42501' });
  const outsider = updatedClient(server, await server.newUser('individual'), space);
  await expect(outsider.push([sent])).rejects.toMatchObject({ code: '42501' });
  expect((await remote.pull(0, 100, ['setPlans'])).find(p => p.id === slot)?.data).toEqual(original);
});

async function fixture(legacy = false) {
  let time = Date.UTC(2026, 5, 2);
  vi.spyOn(Date, 'now').mockImplementation(() => time);
  await db.open();
  const user = await server.newUser('individual');
  const spaces = server.spaces(user);
  const source = spaceLifecycle(db, spaces);
  const personal = await source.personalSpace([]);
  const space = personal.id;
  const remote = updatedClient(server, user, space);
  await source.switchTo(personal);
  await syncSpace(db, remote, space);
  const day = TEST_TEMPLATE.days[0]!;
  const press = day.exercises!.find(e => e.name === 'overhead press')!;
  const pid = await createFromTemplate({ ...TEST_TEMPLATE, weeks: 4, days: [{ ...day, exercises: [press] }] }, 'synthetic');
  const ex = (await db.exercises.where('programId').equals(pid).first())!.id;
  const slot = ex + ':w4:s1';
  const tick = () => time += 1000;
  tick();
  if (legacy) {
    await db.setPlans.update(slot, { override: choice(60), updatedAt: time });
  } else {
    // New automatic slots have a known empty baseline. An imported legacy
    // backup never receives this marker, even after regeneration.
    await db.setPlans.toCollection().modify(p => { (p as Plan).overrideAt = 0; });
    await edit(slot, choice(60));
  }
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  const join = async (d: LiftDB) => {
    await d.open();
    await spaceLifecycle(d, spaces).switchTo(personal);
    await syncSpace(d, remote, space);
  };
  await join(peer);
  expect((await plan(peer, slot)).override?.weight).toBe(60);
  expect(await db.settings.get(restoredGoalKey(slot))).toBeUndefined();
  return { remote, ex, slot, tick, join, space, user, personal, spaces };
}

// Phone A settled the first load, then went offline. B deliberately set or
// cleared the goal for week 4. A subsequently earned a progression.
it.each([
  { change: 'set', progress: true }, { change: 'clear', progress: true },
  { change: 'set', progress: false }, { change: 'clear', progress: false },
])('keeps an explicit $change in an existing space (offline progression = $progress)', async ({ change, progress }) => {
  const { remote, ex, slot, tick, join } = await fixture();
  const selected = change === 'set' ? choice(80) : undefined;
  const at = tick();
  await peer.setPlans.put(explicit(await plan(peer, slot), selected, at));
  expect(await sync(peer, remote)).toBeUndefined();
  expect(await pendingCount(peer)).toBe(0);
  await join(check);
  expect((await plan(check, slot)).override).toEqual(selected);
  tick();
  if (progress) {
    for (const n of [1, 2, 3]) await logSet(ex + ':w1:s' + n, { weight: 45, reps: 12 });
  }
  const earned = progress ? 50 : 45;
  expect(await plan(db, slot)).toMatchObject({ goalWeight: earned, override: { weight: 60 } });
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  expect(await sync(peer, remote)).toBeUndefined();
  expect(await sync(check, remote)).toBeUndefined();
  for (const d of [db, peer, check]) {
    const result = await plan(d, slot);
    expect(result.goalWeight).toBe(earned);
    expect(result.override).toEqual(selected);
    expect(result.overrideAt).toBe(at);
    expect(await pendingCount(d)).toBe(0);
  }
});

async function disagreement(pullOnly = false, clear = false) {
  const setup = await fixture();
  const { slot, remote, tick, ex } = setup;
  const incoming = explicit(await plan(peer, slot), clear ? undefined : choice(80), tick());
  await peer.setPlans.put({ ...incoming });
  expect(await sync(peer, remote)).toBeUndefined();
  // Restore data from before individual overrides had a reliable time.
  const older = await plan(db, slot);
  delete older.overrideAt;
  await db.setPlans.put(older);
  tick();
  for (const n of [1, 2, 3]) await logSet(ex + ':w1:s' + n, { weight: 45, reps: 12 });
  const local = await plan(db, slot);
  expect(local.overrideAt).toBeUndefined();
  expect(local.updatedAt).toBeGreaterThan(incoming.updatedAt);
  expect(local.goalWeight).toBe(50);
  const before = await db.settings.get(cursorKey(remote.space));
  const review = await sync(db, remote, settlePrograms, pullOnly);
  if (!review) throw new Error('missing review');
  expect(review.local).toEqual(local);
  expect(review.remote).toEqual(incoming);
  expect(await plan(db, slot)).toEqual(local);
  expect(await db.settings.get(cursorKey(remote.space))).toEqual(before);
  expect((await remote.pull(0, 100, ['setPlans'])).find(p => p.id === slot)?.data).toEqual(incoming);
  return { ...setup, review };
}

it.each([
  { side: 'local', pull: true, clear: false }, { side: 'remote', pull: true, clear: true },
  { side: 'local', pull: false, clear: true }, { side: 'remote', pull: false, clear: false },
] as const)('preserves both legacy choices through reopen then accepts $side (pull = $pull, clear = $clear)', async ({ side, pull, clear }) => {
  const { slot, review, remote, join } = await disagreement(pull, clear);
  db.close();
  await db.open();
  const repeated = await sync(db, remote, settlePrograms, pull);
  expect(repeated).toEqual(review);
  await resolve(db, remote, review, side, settlePrograms);
  const settled = await plan(db, slot);
  expect(settled.override).toEqual(review[side].override);
  expect(settled.overrideAt).toBeGreaterThan(review.remote.overrideAt!);
  expect(settled.goalWeight).toBe(50);
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  expect(await sync(peer, remote)).toBeUndefined();
  await join(check);
  for (const d of [db, peer, check]) {
    expect(await plan(d, slot)).toEqual(settled);
    expect(await pendingCount(d)).toBe(0);
  }
});

const ordinary = (remote: GoalRemote, resolution?: GoalResolution) => syncGoals(db, remote, {
  resolution, settle: settlePrograms,
});

it.each([false, true])('migrates a local active program and settles a downloaded goal after upgrade (interruption = %s)', async interrupted => {
  const { remote, slot, tick } = await fixture();
  const program = (await plan(db, slot)).programId;
  await db.settings.put({ key: ACTIVE_PROGRAM, value: program });
  await peer.setPlans.put(explicit(await plan(peer, slot), choice(80), tick()));
  await sync(peer, remote);
  const settled: string[] = [];
  const run = (target: GoalRemote) => syncGoals(db, target, { settle: async result => {
    for (const id of result.changedPrograms) {
      settled.push(id);
      await regenerate(id);
    }
    if (result.pulled) await migrateActiveSetting();
  } });
  if (interrupted) {
    let first = true;
    await expect(run({ ...remote, pull: (...args) => {
      if (!first) return Promise.reject(new Error('interrupted after the first page'));
      first = false;
      return remote.pull(...args);
    } })).rejects.toThrow('interrupted after the first page');
    expect((await plan(db, slot)).override).toEqual(choice(80));
    expect(settled).toEqual([]);
    db.close();
    await db.open();
  }
  await run(remote);
  expect(settled).toContain(program);
  expect(await db.settings.get(ACTIVE_PROGRAM)).toBeUndefined();
  expect(await getActiveProgramId()).toBe(program);
  expect(await pendingCount(db)).toBe(0);
  settled.length = 0;
  await run(remote);
  expect(settled).toEqual([]);
});

async function conflict(remote: GoalRemote, resolution?: GoalResolution) {
  try { await ordinary(remote, resolution); }
  catch (error) {
    if (error instanceof GoalConflict) return error;
    throw error;
  }
  throw new Error('missing ordinary goal comparison');
}

it.each(['local', 'incoming'] as const)('shows an ordinary conflict again after closing the database and chooses %s', async side => {
  const { remote, slot, review: pair } = await disagreement(false, side === 'incoming');
  const held = await conflict(remote);
  expect(held.ordinary).toBe('owner');
  expect(held.groups).toMatchObject([{ manualOnly: true, program: 'synthetic', exercise: 'overhead press', week: 4,
    sets: [{ local: pair.local, incoming: pair.remote }] }]);
  expect(held.copies).toHaveLength(0);
  expect(held.blocked).toBeUndefined();
  db.close();
  await db.open();
  const review = await conflict(remote);
  expect(review.groups).toEqual(held.groups);
  const selected = side === 'local' ? pair.local : pair.remote;
  // Presentation data cannot change the authorized decision.
  review.groups[0]!.sets[0]!.local.override = choice(999);
  await ordinary(remote, { review, sides: [side] });
  const merged = await plan(db, slot);
  expect(merged.override).toEqual(selected.override);
  expect(merged.goalWeight).toBe(50);
  expect(merged.overrideAt).toBeGreaterThan(pair.remote.overrideAt!);
  expect(await db.setLogs.count()).toBe(3);
  expect(await pendingCount(db)).toBe(0);
  expect(await sync(peer, remote)).toBeUndefined();
  expect(await plan(peer, slot)).toEqual(merged);
});

it.each(['local', 'remote', 'units', 'day', 'scoped', 'invalid'] as const)(
  'refreshes a stale ordinary review without applying the old decision after %s changes', async change => {
    const { remote, slot, ex, tick } = await disagreement();
    const review = await conflict(remote);
    const here = await plan(db, slot);
    if (change === 'local') await db.setPlans.update(slot, { goalWeight: 55, updatedAt: tick() });
    if (change === 'remote') await peer.setPlans.put(explicit(await plan(peer, slot), choice(97), tick()));
    if (change === 'day') await db.days.update((await db.exercises.get(ex))!.dayId, { name: 'new day', updatedAt: tick() });
    if (change === 'units') await peer.exercises.update(ex, { 'progression.unit': 'kg', updatedAt: tick() });
    if (change === 'scoped') {
      await expect(ordinary({ ...remote, account: 'other' }, { review, sides: ['local'] })).rejects.toThrow('space changed');
      return;
    }
    await sync(peer, remote);
    const decide = vi.spyOn(remote, 'decide');
    const next = await conflict(remote, { review, sides: change === 'invalid' ? 'copy' : ['local'] });
    expect(next.message).toContain('review again');
    expect(await plan(db, slot)).toMatchObject({ override: here.override });
    if (change === 'remote') expect(next.groups[0]?.sets[0]?.incoming.override?.weight).toBe(97);
    if (change === 'day') expect(next.groups[0]?.location).toBe('new day');
    if (change === 'units') expect(next.blocked).toContain('units changed');
    if (change !== 'remote' && change !== 'units') expect(decide).not.toHaveBeenCalled();
    expect((await remote.context(slot)).plan.override?.weight).toBe(change === 'remote' ? 97 : 80);
  },
);

it('does not carry the first decision into the next disputed set', async () => {
  const { remote, ex, tick } = await fixture();
  for (const index of [1, 2]) {
    const slot = ex + ':w4:s' + index;
    const legacy = { ...await plan(db, slot), override: choice(60 + index), updatedAt: tick() };
    delete legacy.overrideAt;
    await db.setPlans.put(legacy);
    await peer.setPlans.put(explicit(await plan(peer, slot), choice(80 + index), tick()));
  }
  await sync(peer, remote);
  const first = await conflict(remote);
  expect(first.groups).toHaveLength(1);
  const second = await conflict(remote, { review: first, sides: ['local'] });
  expect(second.groups).toHaveLength(1);
  expect(second.groups[0]?.sets[0]?.local.setNumber).toBe(2);
  expect(second.message).not.toContain('changed');
  expect((await remote.context(ex + ':w4:s1')).plan.override).toEqual(choice(61));
  expect((await remote.context(ex + ':w4:s2')).plan.override).toEqual(choice(82));
  expect((await plan(db, ex + ':w4:s2')).override).toEqual(choice(62));
  await ordinary(remote, { review: second, sides: ['incoming'] });
  expect((await plan(db, ex + ':w4:s2')).override).toEqual(choice(82));
  expect(await pendingCount(db)).toBe(0);
});

it.each([false, true])('only lets a current client adopt the trainer choice (revoked = %s)', async revoked => {
  const { remote: owner, slot, tick } = await fixture();
  const { space, trainer, inviteCode } = await server.newSpace();
  const account = await server.newClient(inviteCode);
  const coach = updatedClient(server, trainer, space);
  const client = updatedClient(server, account, space);
  const spaces = server.spaces(account);
  const assigned = (await spaces.mySpaces()).find(s => s.id === space)!;
  await coach.push(await owner.pull(0, 100, RECORD_KINDS));
  await check.open();
  await spaceLifecycle(check, spaces).switchTo(assigned);
  const run = (resolution?: GoalResolution) => syncGoals(check, client, { writable: CLIENT_WRITABLE, resolution });
  await run();
  const prior = await plan(check, slot);
  const legacy = { ...prior };
  delete legacy.overrideAt;
  await check.setPlans.put({ ...legacy });
  await coach.push([push(explicit(prior, choice(90), tick()))]);
  const before = await coach.context(slot);
  const review = await run().catch(error => error as GoalConflict);
  if (!(review instanceof GoalConflict)) throw new Error('expected a client review');
  expect(review.ordinary).toBe('client');
  const again = await run({ review, sides: ['local'] }).catch(error => error as GoalConflict);
  if (!(again instanceof GoalConflict)) throw new Error('a client chose the local goal');
  expect(again.ordinary).toBe('client');
  await expect(client.decide(push(legacy), { local: legacy, remote: before.plan, rev: before.rev, side: 'local' }))
    .rejects.toMatchObject({ code: '42501' });
  if (revoked) {
    await server.spaces(trainer).removeClient(space);
    await expect(run({ review: again, sides: ['incoming'] })).rejects.toMatchObject({ code: '42501' });
    expect(await plan(check, slot)).toEqual(legacy);
    expect(await pendingCount(check)).toBe(1);
  } else {
    await run({ review: again, sides: ['incoming'] });
    expect(await plan(check, slot)).toEqual(before.plan);
    expect(await pendingCount(check)).toBe(0);
  }
  expect(await coach.context(slot)).toEqual(before);
});

it.each(['same', 'different unit', 'different set count', 'unknown'] as const)('recovers a disputed queued goal in its own account (%s)', async mode => {
  const { remote, space, user, slot, tick, spaces } = await fixture();
  await claimAccount(db, user);
  if (mode === 'different unit') {
    const { exerciseId } = await plan(db, slot);
    await db.exercises.update(exerciseId, { perSide: { weight: true }, updatedAt: tick() });
    await sync(db, remote);
    await sync(peer, remote);
  }
  const saved = { ...await plan(db, slot), override: choice(70), updatedAt: tick() };
  delete saved.overrideAt;
  await db.setPlans.put({ ...saved });
  await peer.setPlans.put(explicit(await plan(peer, slot), choice(80), tick()));
  await sync(peer, remote);
  const other = await server.newUser('individual');
  expect(await claimAccount(db, other, mode === 'unknown' ? undefined : captureGoalSource)).toBe(true);
  if (mode === 'different unit') {
    await peer.exercises.update(saved.exerciseId, { 'progression.unit': 'kg', perSide: {}, updatedAt: tick() });
    await sync(peer, remote);
  }
  if (mode === 'different set count') {
    await peer.exercises.update(saved.exerciseId, exercise => {
      exercise.weekSetCounts[4] = 12;
      exercise.updatedAt = tick();
    });
    await sync(peer, remote);
  }
  expect(await db.setPlans.count()).toBe(0);
  expect(await db.settings.get('account.kept:' + user)).toBeDefined();
  await sendKept(db, other, [], () => { throw new Error('wrong account'); }, () => {});
  expect(await db.settings.get('account.kept:' + user)).toBeDefined();
  await claimAccount(db, user);
  const life = spaceLifecycle(db, spaces);
  const run = async (resolution?: GoalResolution) => {
    const { spaces: memberships, destination } = await life.refresh();
    const protocol = goalSpaces(id => updatedClient(server, user, id));
    await sendKept(db, user, memberships, protocol.remote, () => {}, protocol.onKeptFailure);
    await protocol.sync(db, space, { destination, resolution });
  };
  const warning = vi.spyOn(console, 'warn');
  const review = await run().catch(error => error as GoalConflict);
  if (!(review instanceof GoalConflict)) throw new Error('expected review after sign-in');
  expect(review.ordinary).toBe('owner');
  expect(review.groups[0]?.sets[0]).toMatchObject({ local: saved, incoming: { override: choice(80) } });
  expect(warning).not.toHaveBeenCalled();
  if (mode !== 'same') {
    expect(review.blocked).toContain('unit could not be verified');
    const group = review.groups[0]!;
    expect(group.unit).toBe(mode === 'unknown' ? undefined : 'lb');
    if (mode === 'different unit') {
      expect(group.localSide).toEqual({ weight: true });
      expect(group.incomingUnit).toBe('kg');
      expect(group.incomingSide).toEqual({});
    }
    expect(review.copies).toEqual([]);
    expect(await db.settings.get('account.kept:' + user)).toBeDefined();
    expect((await plan(db, slot)).override).toEqual(choice(80));
    expect((await remote.context(slot)).plan.override).toEqual(choice(80));
    return;
  }
  expect(await db.settings.get('account.kept:' + user)).toBeUndefined();
  expect(await pendingCount(db)).toBe(1);
  expect((await remote.context(slot)).plan.override).toEqual(choice(80));
  await run({ review, sides: ['local'] });
  expect((await remote.context(slot)).plan.override).toEqual(choice(70));
  expect(await pendingCount(db)).toBe(0);
});

it('waits for both releases and resumes an old device with its original cursor, choice and training', async () => {
  const { remote, user, space, slot } = await disagreement();
  const prior = await db.recordTable('setPlans').get(slot);
  const cursor = await db.settings.get(cursorKey(space));
  const v1 = server.remote(user, space);
  await expect(v1.pull(0, 10, ['setPlans'])).rejects.toMatchObject({ code: '42501' });
  for (const v of [0, 1, 3]) {
    const other = updatedClient(server, user, space, v);
    await expect(ordinary(other)).rejects.toBeInstanceOf(UpdateRequired);
    await expect(other.push([push(await plan(db, slot))])).rejects.toBeInstanceOf(UpdateRequired);
    await expect(other.pull(0, 10, ['setPlans'])).rejects.toBeInstanceOf(UpdateRequired);
  }
  await expect(asUser(server.pg, user, tx => tx.query('delete from workout_draft.releases')))
    .rejects.toMatchObject({ code: '42501' });
  const review = await conflict(remote);
  for (const platform of ['web', 'iphone']) {
    await server.pg.query('update workout_draft.releases set version = 1 where client = $1', [platform]);
    try {
      await expect(ordinary(remote, { review, sides: ['local'] })).rejects.toBeInstanceOf(UpdateRequired);
      await expect(remote.pull(0, 1, ['setPlans'])).rejects.toBeInstanceOf(UpdateRequired);
      await expect(remote.push([])).rejects.toBeInstanceOf(UpdateRequired);
    } finally {
      await server.pg.query('update workout_draft.releases set version = 2 where client = $1', [platform]);
    }
  }
  expect(await db.recordTable('setPlans').get(slot)).toEqual(prior);
  expect(await db.settings.get(cursorKey(space))).toEqual(cursor);
  expect(await db.setLogs.count()).toBe(3);
  const fresh = await conflict(remote);
  expect(fresh.groups).toEqual(review.groups);
  await ordinary(remote, { review: fresh, sides: ['incoming'] });
  expect((await plan(db, slot)).override?.weight).toBe(80);
  expect(await pendingCount(db)).toBe(0);
});

it('fails closed with no, malformed or newer service capabilities', async () => {
  for (const response of [null, {}, { web: 2, iphone: 2 }, { web: 2, iphone: 2, server: 3 },
    { web: 2, iphone: '2', server: 2 }]) {
    await expect(requireCompatible(async () => response)).rejects.toBeInstanceOf(UpdateRequired);
  }
  await expect(requireCompatible(async () => { throw { code: 'PGRST202' }; })).rejects.toBeInstanceOf(UpdateRequired);
  await expect(requireCompatible(async () => { throw new Error('offline'); })).rejects.toThrow('offline');
});

it('rejects an obsolete choice after another device edits the slot', async () => {
  const { slot, remote, review, tick } = await disagreement();
  const changed = explicit(await plan(peer, slot), choice(85), tick());
  await peer.setPlans.put({ ...changed });
  await sync(peer, remote);
  await expect(resolve(db, remote, review, 'local')).rejects.toThrow('review changed');
  expect(await plan(db, slot)).toEqual(review.local);
  const refreshed = await sync(db, remote);
  expect(refreshed?.remote).toEqual(changed);
  expect(refreshed?.rev).toBeGreaterThan(review.rev);
});

it('rejects stale reviews after a local change, a different sign-in, or returning to the same space', async () => {
  const { slot, remote, space, review, tick } = await disagreement();
  const decide = vi.spyOn(remote, 'decide');
  await expect(resolve(db, { ...remote, account: 'someone-else' }, review, 'remote')).rejects.toThrow('space changed');
  await db.setPlans.update(slot, { goalReps: 12, updatedAt: tick() });
  await expect(resolve(db, remote, review, 'local')).rejects.toThrow('review changed');
  await db.setPlans.put({ ...review.local });
  await db.settings.put({ key: SHOWN_SPACE, value: JSON.stringify({ id: space, name: 'home', personal: true, generation: 'new' }) });
  await expect(resolve(db, remote, review, 'local')).rejects.toThrow('space changed');
  expect(decide).not.toHaveBeenCalled();
});

it('retains a known offline choice on pull, pushes the combined row, and settles without a loop', async () => {
  const { slot, tick, remote } = await fixture();
  await peer.setPlans.update(slot, { goalWeight: 52, updatedAt: tick() });
  await edit(slot, choice(94));
  const mine = await plan(db, slot);
  await peer.setPlans.update(slot, { updatedAt: tick() });
  await sync(peer, remote);
  expect(await sync(db, remote, undefined, true)).toBeUndefined();
  expect(await plan(db, slot)).toMatchObject({ goalWeight: 52, override: choice(94), overrideAt: mine.overrideAt });
  expect(await pendingCount(db)).toBe(1);
  expect(await sync(db, remote)).toBeUndefined();
  expect(await sync(peer, remote)).toBeUndefined();
  expect(await plan(peer, slot)).toEqual(await plan(db, slot));
  expect(await pendingCount(db)).toBe(0);
});

it('reviews equal explicit timestamps with different choices even when one generated row is newer', async () => {
  const { slot, tick, remote } = await fixture();
  const at = tick();
  await peer.setPlans.put(explicit(await plan(peer, slot), choice(80), at));
  await sync(peer, remote);
  await edit(slot, undefined);
  await db.setPlans.update(slot, { goalWeight: 90, updatedAt: tick() });
  const review = await sync(db, remote);
  expect(review?.local.override).toBeUndefined();
  expect(review?.remote.override).toEqual(choice(80));
  expect(review?.remote.overrideAt).toEqual(review?.local.overrideAt);
});

it('also holds an unversioned server choice instead of dating it from its row', async () => {
  const { slot, remote, tick } = await fixture(true);
  tick();
  await edit(slot, undefined);
  const review = await sync(db, remote);
  if (!review) throw new Error('missing review');
  expect(review.local.override).toBeUndefined();
  expect(review.remote.override).toEqual(choice(60));
  expect(review.remote.overrideAt).toBeUndefined();
  await resolve(db, remote, review, 'local', settlePrograms);
  const result = await plan(db, slot);
  expect(result.override).toBeUndefined();
  expect(result.overrideAt).toBeGreaterThan(review.local.overrideAt!);
});

it('keeps the local edit dirty when a push reply arrives after a later edit', async () => {
  const { slot, remote, tick } = await fixture();
  tick();
  await edit(slot, choice(75));
  const pushReal = remote.push;
  const send = vi.spyOn(remote, 'push').mockImplementationOnce(async rows => {
    const response = await pushReal(rows);
    tick();
    await edit(slot, choice(92));
    return response;
  });
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  expect(send.mock.calls.filter(([rows]) => rows.some(row => row.id === slot))).toHaveLength(2);
  expect(await sync(peer, remote)).toBeUndefined();
  expect((await plan(peer, slot)).override).toEqual(choice(92));
  expect(await pendingCount(db)).toBe(0);
});

it('does not install a review reply over an edit made during the request', async () => {
  const { slot, remote, review, tick } = await disagreement();
  const decide = remote.decide;
  vi.spyOn(remote, 'decide').mockImplementationOnce(async (row, requested) => {
    const reply = await decide(row, requested);
    tick();
    await edit(slot, choice(93));
    return reply;
  });
  await expect(resolve(db, remote, review, 'remote')).rejects.toThrow('review changed');
  expect((await plan(db, slot)).override).toEqual(choice(93));
  expect((await db.recordTable('setPlans').get(slot))?.dirty).toBe(1);
});

it.each(['before', 'during'])('does not confirm over a plan refused %s the decision request', async timing => {
  const { remote, review, slot } = await disagreement();
  const key = spaceRecordSet(remote.space).refusedKey;
  const refuse = () => db.syncWrite(async () => {
    await db.setPlans.put(review.local);
    await db.settings.put({ key, value: JSON.stringify([{ kind: 'setPlans', id: slot, reason: 'too large' }]) });
  });
  const decide = remote.decide;
  const sent = vi.spyOn(remote, 'decide').mockImplementationOnce(async (row, choice) => {
    const result = await decide(row, choice);
    await refuse();
    return result;
  });
  if (timing === 'before') await refuse();
  await expect(resolve(db, remote, review, 'remote')).rejects.toThrow('refused');
  expect(sent).toHaveBeenCalledTimes(timing === 'before' ? 0 : 1);
  expect(await plan(db, slot)).toEqual(review.local);
  expect(await db.settings.get(key)).toBeDefined();
});

it('retains a refused plan and the original cursor when a refusal arrives during a pull', async () => {
  const { remote, slot, tick } = await fixture();
  const here = await plan(db, slot);
  const { refusedKey, cursorKey } = spaceRecordSet(remote.space);
  const before = await db.settings.get(cursorKey);
  await peer.setPlans.put(explicit(await plan(peer, slot), choice(85), tick()));
  expect(await sync(peer, remote)).toBeUndefined();
  const pull = remote.pull;
  vi.spyOn(remote, 'pull').mockImplementationOnce(async (...args) => {
    const page = await pull(...args);
    expect(page.some(row => row.id === slot)).toBe(true);
    await db.settings.put({ key: refusedKey, value: JSON.stringify([{ kind: 'setPlans', id: slot, reason: 'invalid' }]) });
    return page;
  });
  await expect(sync(db, remote, settlePrograms, true)).rejects.toThrow('refused');
  expect(await plan(db, slot)).toEqual(here);
  expect(await db.settings.get(cursorKey)).toEqual(before);
  expect(await db.settings.get(refusedKey)).toBeDefined();
});

it('a plan-only change propagates through later weeks but leaves frozen goals alone', async () => {
  const { ex, tick, remote } = await fixture();
  const frozen = ex + ':w1:s1';
  const second = ex + ':w2:s1';
  const third = ex + ':w3:s1';
  tick();
  await logSet(frozen, { weight: 45, reps: 5 });
  await sync(db, remote, settlePrograms);
  const before = await plan(db, frozen);
  const value = { ...choice(72), propagate: true };
  const at = tick();
  await peer.setPlans.put(explicit(await plan(peer, second), value, at));
  expect(await sync(peer, remote)).toBeUndefined();
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  expect(await plan(db, frozen)).toEqual(before);
  expect((await plan(db, second)).overrideAt).toBe(at);
  expect((await plan(db, third)).goalWeight).toBe(72);
  expect((await plan(db, third)).overrideAt).toBe(0);
  expect(await pendingCount(db)).toBe(0);
  expect(await sync(peer, remote)).toBeUndefined();
  expect((await plan(peer, third)).goalWeight).toBe(72);
});

it('does not transfer the previous manual override to a replacement or resurrect a deleted slot', async () => {
  const { slot, tick, remote } = await fixture();
  const before = await plan(db, slot);
  const newer = tick();
  const replacement: Plan = { ...before, createdAt: newer, updatedAt: newer, overrideAt: 0 };
  delete replacement.override;
  await remote.push([push(replacement)]);
  expect(await sync(db, remote)).toBeUndefined();
  expect(await plan(db, slot)).toEqual(replacement);
  const deletion = tick();
  await remote.push([push({ ...replacement, deletedAt: deletion, updatedAt: deletion })]);
  await remote.push([push(before)]);
  expect(await sync(db, remote)).toBeUndefined();
  expect((await plan(db, slot)).deletedAt).toBe(deletion);
});

it('respects shared-space ownership and preserves a trainer choice under newer client progression', async () => {
  const { space, trainer, inviteCode } = await server.newSpace();
  const coach = updatedClient(server, trainer, space);
  const client = updatedClient(server, await server.newClient(inviteCode), space);
  const first: Plan = {
    id: 'ex:w2:s1', exerciseId: 'ex', programId: 'coach-program', week: 2, setNumber: 1,
    goalWeight: 45, goalReps: 8, createdAt: 100, updatedAt: 100, overrideAt: 0,
  };
  await coach.push([push(first)]);
  await coach.push([push(explicit(first, choice(72), 101))]);
  const [reply] = await client.push([push({ ...first, goalWeight: 50, updatedAt: 102 })]);
  expect(reply?.data).toMatchObject({ overrideAt: 101, override: choice(72), goalWeight: 50 });
  expect((await coach.pull(0, 10, ['setPlans']))[0]?.data).toEqual(reply?.data);
  await expect(client.push([{ kind: 'noteReplies', id: 'reply', updated_at: 10,
    data: { id: 'reply', createdAt: 10, updatedAt: 10 } }])).rejects.toMatchObject({ code: '42501' });
});

it('stamps future clears and their Undo but leaves ordinary regeneration alone', async () => {
  const { ex, slot, tick } = await fixture();
  const earlier = ex + ':w2:s1';
  const sibling = ex + ':w2:s2';
  const at = tick();
  const undo = await edit(earlier, { ...choice(85), propagate: true });
  const cleared = await plan(db, slot);
  expect(cleared.overrideAt).toBe(at);
  expect(cleared.override).toBeUndefined();
  expect((await plan(db, earlier)).overrideAt).toBe(at);
  expect((await plan(db, sibling)).overrideAt).toBe(0);
  const when = tick();
  await undo();
  expect(await plan(db, slot)).toMatchObject({ overrideAt: when, override: choice(60) });
  expect((await plan(db, earlier)).overrideAt).toBe(when);
  expect((await plan(db, earlier)).override).toBeUndefined();
  const again = tick();
  await undo();
  await regenerate((await plan(db, slot)).programId);
  expect(again).toBeGreaterThan(when);
  expect((await plan(db, slot)).overrideAt).toBe(when);
});

it('keeps a newer generated row timestamp through a slow-clock edit, Undo and stale Undo', async () => {
  const { slot, tick } = await fixture();
  const ahead = tick() + 30000;
  const previous = { ...await plan(db, slot), updatedAt: ahead, overrideAt: ahead - 3 };
  await db.setPlans.put(previous);
  const undo = await edit(slot, undefined);
  expect(await plan(db, slot)).toMatchObject({ updatedAt: ahead, overrideAt: ahead - 2 });
  await undo();
  expect(await plan(db, slot)).toMatchObject({ updatedAt: ahead, overrideAt: ahead - 1, override: choice(60) });

  const staleUndo = await edit(slot, choice(75));
  await edit(slot, choice(80));
  const latest = await plan(db, slot);
  expect(latest).toMatchObject({ updatedAt: ahead, overrideAt: ahead + 1, override: choice(80) });
  await expect(staleUndo()).rejects.toThrow('goals changed');
  expect(await plan(db, slot)).toEqual(latest);
});

it('bounds the explicit clock independently, rejects malformed times and keeps later training usable', async () => {
  const { slot, remote, tick } = await fixture();
  const base = await plan(db, slot);
  const far = Number.MAX_SAFE_INTEGER;
  const future = { ...explicit(base, choice(72), tick()), overrideAt: far };
  const [clamped] = await remote.push([push(future)]);
  expect(clamped?.data.updatedAt).toBe(future.updatedAt);
  const stamp = (clamped?.data as Plan).overrideAt!;
  expect(stamp).toBeGreaterThan(0);
  expect(stamp).toBeLessThan(far);
  for (const invalid of [-1, 0, 1.5, far + 1]) {
    await expect(remote.push([push({ ...future, overrideAt: invalid })])).rejects.toThrow('invalid override time');
  }
  const corrected = explicit(clamped!.data as Plan, undefined, stamp + 1);
  await remote.push([push(corrected)]);
  const read = (await remote.pull(0, 100, ['setPlans'])).find(p => p.id === slot)?.data;
  expect(read).toEqual(corrected);
});

async function stagedBackup(timing: string, serverClear = false, newerManual?: 'local' | 'incoming') {
  const { remote, ex, slot, tick, space, personal, spaces, join } = await fixture();
  const incoming = explicit(await plan(peer, slot), serverClear ? undefined : choice(80), tick());
  if (newerManual === 'local') {
    // The lifter reaffirmed the phone's goal after the account edit, but
    // the account regenerated the whole row more recently than that.
    tick();
    await edit(slot, choice(60));
    incoming.updatedAt = tick();
  }
  const file = await phoneSnapshot(db, personal);
  const section = file.spaces[0]!;
  if (!newerManual) for (const row of section.records.setPlans ?? []) delete (row as Plan).overrideAt;
  const restoredAt = newerManual ? (await plan(db, slot)).overrideAt : undefined;
  await peer.setPlans.put({ ...incoming });
  expect(await sync(peer, remote)).toBeUndefined();
  await db.delete();
  await db.open();
  tick();
  const preview = previewRestore(await localLookup(), section, file.account);
  expect(await applyRestore(preview)).toBe(preview.put.length);
  expect((await plan(db, slot)).overrideAt).toBe(restoredAt);
  const activity = async () => {
    tick();
    for (const n of [1, 2, 3]) await logSet(ex + ':w1:s' + n, { weight: 45, reps: 12 });
    expect((await plan(db, slot)).goalWeight).toBe(50);
    expect((await plan(db, slot)).overrideAt).toBe(restoredAt);
  };
  if (timing === 'offline' || timing === 'deliberate clear') await activity();
  if (timing === 'deliberate clear') await edit(slot, undefined);
  const lifecycle = spaceLifecycle(db, { ...spaces, async mySpaces() {
    const list = await spaces.mySpaces();
    if (timing === 'discovery') await activity();
    return list;
  } });
  expect((await lifecycle.refresh()).space?.id).toBe(space);
  const send = vi.spyOn(remote, 'push');
  // Let the real first load bind these local programs before its first
  // page arrives. Resume the same load up to the point of comparison.
  const interrupted = new Error('first page interrupted');
  await expect(syncSpace(db, {
    pull: async () => { throw interrupted; },
    push: rows => remote.push(rows),
  }, space)).rejects.toBe(interrupted);
  expect(await db.loadingNow()).toMatchObject({ space, local: [(await plan(db, slot)).programId] });
  expect(await db.staged.count()).toBe(0);
  expect(send).not.toHaveBeenCalled();
  await syncOnce(db, remote, space, { staged: true, pullOnly: true });
  if (timing === 'staged') await activity();
  return { remote, ex, slot, tick, space, send, incoming, join, restored: section.records.setPlans };
}

it.each(['offline', 'discovery', 'staged', 'deliberate clear'])(
  'keeps the real legacy backup separate through the first pull and relaunch (%s)', async timing => {
    const { remote, slot, incoming, send } = await stagedBackup(timing);
    const reviews = await stagedReviews(db, remote);
    if (timing === 'deliberate clear') {
      expect(reviews).toEqual([]);
      expect((await plan(db, slot)).override).toBeUndefined();
      expect((await plan(db, slot)).overrideAt).toBeGreaterThan(incoming.overrideAt!);
    } else {
      expect(reviews).toHaveLength(1);
      expect(reviews[0]?.local).toMatchObject({ override: choice(60), goalWeight: 50 });
      expect(reviews[0]?.remote).toEqual(incoming);
      await expect(resolve(db, remote, reviews[0]!, 'local')).rejects.toThrow('finish first load first');
    }
    db.close();
    await db.open();
    expect(await stagedReviews(db, remote)).toEqual(reviews);
    expect((await db.staged.get(['setPlans', slot]))?.data).toEqual(incoming);
    expect((await plan(peer, slot)).override).toEqual(choice(80));
    expect(send).not.toHaveBeenCalled();
  });

it.each([
  { timing: 'offline', side: 'local', clear: false }, { timing: 'staged', side: 'remote', clear: false },
  { timing: 'discovery', side: 'local', clear: true }, { timing: 'offline', side: 'remote', clear: true },
] as const)('review on first load keeps the $side choice and earned progression ($timing, clear $clear)', async ({ timing, side, clear }) => {
  const { remote, slot, tick, send, join } = await stagedBackup(timing, clear);
  const initial = await previewFirst(db, remote);
  db.close();
  await db.open();
  const review = await previewFirst(db, remote);
  expect(review).toEqual(initial);
  expect(review.local.override).toEqual(choice(60));
  expect(review.remote.override).toEqual(clear ? undefined : choice(80));
  expect(send).not.toHaveBeenCalled();
  tick();
  expect(await confirmFirst(db, remote, review, side, settlePrograms)).toBeUndefined();
  expect(await db.loadingNow()).toBeUndefined();
  expect(await db.staged.count()).toBe(0);
  expect(await sync(peer, remote)).toBeUndefined();
  await join(check);
  for (const d of [db, peer, check]) {
    const value = await plan(d, slot);
    expect(value.goalWeight).toBe(50);
    expect(value.override).toEqual(side === 'local' ? choice(60) : clear ? undefined : choice(80));
    expect(value.overrideAt).toBeGreaterThan(initial.remote.overrideAt!);
    expect(await d.setLogs.count()).toBe(3);
    expect(await pendingCount(d)).toBe(0);
  }
});

it('rolls the first-load decision back if regeneration fails and lets the owner retry', async () => {
  const { remote, slot, send, tick } = await stagedBackup('offline');
  const decision = vi.spyOn(remote, 'decide');
  const review = await previewFirst(db, remote);
  tick();
  await expect(confirmFirst(db, remote, review, 'local', async result => {
    await settlePrograms(result);
    throw new Error('interrupted');
  })).rejects.toThrow('interrupted');
  expect(await stagedReviews(db, remote)).toEqual([review]);
  expect((await plan(db, slot)).override).toEqual(choice(60));
  expect(send).not.toHaveBeenCalled();
  expect(decision).not.toHaveBeenCalled();
  expect(await confirmFirst(db, remote, review, 'local', settlePrograms)).toBeUndefined();
  expect(decision).toHaveBeenCalledTimes(1);
});

it('keeps both alternatives through a lost connection before first-load confirmation reaches the service', async () => {
  const { remote, slot, tick, send } = await stagedBackup('offline');
  const review = await previewFirst(db, remote);
  vi.spyOn(remote, 'decide').mockRejectedValueOnce(new Error('offline'));
  tick();
  await expect(confirmFirst(db, remote, review, 'remote', settlePrograms)).rejects.toThrow('offline');
  expect(send).not.toHaveBeenCalled();
  db.close();
  await db.open();
  const again = await sync(db, remote, settlePrograms);
  expect(again?.local.override).toEqual(choice(60));
  expect(again?.remote.override).toEqual(choice(80));
  await resolve(db, remote, again!, 'remote', settlePrograms);
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  expect((await plan(db, slot)).override).toEqual(choice(80));
  expect((await plan(db, slot)).goalWeight).toBe(50);
});

it.each(['local', 'remote', 'identity'])('refuses a stale first-load comparison after a change to %s', async change => {
  const { remote, slot, tick, send } = await stagedBackup('offline');
  const decision = vi.spyOn(remote, 'decide');
  const review = await previewFirst(db, remote);
  tick();
  if (change === 'local') await edit(slot, choice(72));
  if (change === 'remote') {
    await peer.setPlans.put(explicit(await plan(peer, slot), choice(85), tick()));
    expect(await sync(peer, remote)).toBeUndefined();
    send.mockClear();
  }
  const current = change === 'identity' ? { ...remote, account: 'other' } : remote;
  await expect(confirmFirst(db, current, review, 'local', settlePrograms)).rejects.toThrow();
  expect(await db.loadingNow()).toBeDefined();
  expect((await plan(db, slot)).override).toEqual(change === 'local' ? choice(72) : choice(60));
  expect(((await db.staged.get(['setPlans', slot]))?.data as Plan).override).toEqual(change === 'remote' ? choice(85) : choice(80));
  expect(decision).not.toHaveBeenCalled();
  expect(send).not.toHaveBeenCalled();
});

it.each(['trained', 'structure', 'multiple'])('keeps the full first-load review for %s conflicts', async condition => {
  const { remote, ex, slot, tick, send } = await stagedBackup('offline');
  const decision = vi.spyOn(remote, 'decide');
  const at = tick();
  if (condition === 'trained') await logSet(slot, { weight: 60, reps: 5 });
  if (condition === 'structure') await db.exercises.update(ex, { name: 'changed', updatedAt: at });
  if (condition === 'multiple') await db.setPlans.update(ex + ':w3:s1', { override: choice(65), updatedAt: at });
  await expect(previewFirst(db, remote)).rejects.toThrow(condition === 'structure' ? 'structure changed' : 'requires full training review');
  expect(await db.loadingNow()).toBeDefined();
  expect((await plan(db, slot)).override).toEqual(choice(60));
  expect(((await db.staged.get(['setPlans', slot]))?.data as Plan).override).toEqual(choice(80));
  expect(decision).not.toHaveBeenCalled();
  expect(send).not.toHaveBeenCalled();
});

it('a lost acknowledgement after the first review neither repeats the edit nor loses the logged sets', async () => {
  const { remote, slot, join, tick } = await stagedBackup('discovery');
  const review = await previewFirst(db, remote);
  const decide = remote.decide;
  const send = vi.spyOn(remote, 'decide').mockImplementationOnce(async (row, decision) => {
    await decide(row, decision);
    throw new Error('reply interrupted');
  });
  tick();
  await expect(confirmFirst(db, remote, review, 'local', settlePrograms)).rejects.toThrow('reply interrupted');
  const accepted = (await remote.pull(0, 100, ['setPlans'])).find(p => p.id === slot)!.data as Plan;
  expect(accepted.override).toEqual(choice(60));
  expect(accepted.overrideAt).toBeGreaterThan(review.remote.overrideAt!);
  db.close();
  await db.open();
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  expect(await sync(peer, remote)).toBeUndefined();
  await join(check);
  for (const d of [db, peer, check]) {
    expect(await plan(d, slot)).toMatchObject({ override: choice(60), goalWeight: 50, overrideAt: accepted.overrideAt });
    expect(await d.setLogs.count()).toBe(3);
    expect(await pendingCount(d)).toBe(0);
  }
  expect(send).toHaveBeenCalledTimes(1);
});

it('a lost reply after choosing the other phone must retain both values until the next review', async () => {
  const { remote, slot, join, tick } = await stagedBackup('offline');
  const review = await previewTraining(db, remote);
  const decide = remote.decide;
  vi.spyOn(remote, 'decide').mockImplementationOnce(async (row, choice) => {
    await decide(row, choice);
    throw new Error('reply interrupted');
  });
  tick();
  await expect(finishFirst(db, remote, settlePrograms, { review, sides: ['incoming'] })).rejects.toThrow('reply interrupted');
  db.close();
  await db.open();
  const retry = await sync(db, remote, settlePrograms);
  expect(retry?.local.override).toEqual(choice(60));
  expect(retry?.remote.override).toEqual(choice(80));
  expect(await pendingCount(db)).toBeGreaterThan(0);
  expect(await db.setLogs.count()).toBe(3);
  await resolve(db, remote, retry!, 'remote', settlePrograms);
  expect(await sync(db, remote, settlePrograms)).toBeUndefined();
  await join(check);
  for (const d of [db, check]) {
    expect((await plan(d, slot)).override).toEqual(choice(80));
    expect((await plan(d, slot)).goalWeight).toBe(50);
    expect(await d.setLogs.count()).toBe(3);
    expect(await pendingCount(d)).toBe(0);
  }
});

it('reviews multiple weeks together, preserving the earned goals and the selected manual values', async () => {
  const { remote, slot, ex, tick, join } = await stagedBackup('staged');
  const third = ex + ':w3:s1';
  await db.setPlans.update(third, { override: choice(65), updatedAt: tick() });
  const review = await previewTraining(db, remote);
  expect(review.blocked).toBeUndefined();
  expect(review.groups.map(g => g.week).sort()).toEqual([3, 4]);
  expect(review.groups.every(g => g.manualOnly)).toBe(true);
  const send = vi.spyOn(remote, 'decideAll');
  await expect(finishFirst(db, remote, settlePrograms, { review, sides: ['local'] })).rejects.toThrow();
  expect(send).not.toHaveBeenCalled();
  expect(await db.loadingNow()).toBeDefined();
  const sides = review.groups.map(g => g.week === 3 ? 'local' as const : 'incoming' as const);
  expect(await finishFirst(db, remote, settlePrograms, { review, sides })).toBeUndefined();
  expect(send).toHaveBeenCalledTimes(1);
  expect(send.mock.calls[0]![1]).toHaveLength(2);
  expect(await sync(peer, remote)).toBeUndefined();
  await join(check);
  for (const phone of [db, peer, check]) {
    expect(await plan(phone, third)).toMatchObject({ goalWeight: 50, override: choice(65) });
    expect(await plan(phone, slot)).toMatchObject({ goalWeight: 50, override: choice(80) });
    expect(await phone.setLogs.count()).toBe(3);
    expect(await pendingCount(phone)).toBe(0);
  }
});

it.each(['missing', 'duplicate', 'wrong value', 'wrong slot'])('rejects a %s second review reply before replacing either local goal', async fault => {
  const { remote, slot, ex, tick } = await stagedBackup('offline');
  const third = ex + ':w3:s1';
  await db.setPlans.update(third, { override: choice(65), updatedAt: tick() });
  const review = await previewTraining(db, remote);
  const send = remote.decideAll;
  vi.spyOn(remote, 'decideAll').mockImplementationOnce(async (rows, decisions) => {
    const response = await send(rows, decisions);
    expect(response).toHaveLength(2);
    const first = response[0]!, last = response[1]!;
    if (fault === 'missing') return [first];
    if (fault === 'duplicate') return [first, first];
    const change = fault === 'wrong slot' ? { week: 2 } : { override: choice(95) };
    return [first, { ...last, data: { ...last.data, ...change } }];
  });
  await expect(finishFirst(db, remote, settlePrograms, { review, sides: ['incoming', 'incoming'] }))
    .rejects.toThrow('invalid review reply');
  db.close();
  await db.open();
  for (const [id, weight] of [[third, 65], [slot, 60]] as const) {
    expect(await plan(db, id)).toMatchObject({ override: choice(weight), goalWeight: 50 });
    expect((await db.recordTable('setPlans').get(id))?.dirty).toBe(1);
  }
  expect(await db.setLogs.count()).toBe(3);
  expect(await sync(db, remote, settlePrograms)).toBeDefined();
});

it('rejects the whole decision if another phone changes the last slot while the batch is in flight', async () => {
  const { remote, slot, ex, tick } = await stagedBackup('offline');
  const third = ex + ':w3:s1';
  await db.setPlans.update(third, { override: choice(65), updatedAt: tick() });
  const review = await previewTraining(db, remote);
  const before = await plan(peer, third);
  const send = remote.decideAll;
  vi.spyOn(remote, 'decideAll').mockImplementationOnce(async (rows, decisions) => {
    await peer.setPlans.put(explicit(await plan(peer, slot), choice(97), tick()));
    expect(await sync(peer, remote)).toBeUndefined();
    return send(rows, decisions);
  });
  await expect(finishFirst(db, remote, settlePrograms, { review, sides: ['local', 'local'] }))
    .rejects.toThrow('review changed');
  const stored = await remote.pull(0, 100, ['setPlans']);
  expect(stored.find(r => r.id === third)?.data).toEqual(before);
  expect(stored.find(r => r.id === slot)?.data).toMatchObject({ override: choice(97) });
  db.close();
  await db.open();
  expect((await plan(db, third)).override).toEqual(choice(65));
  expect((await plan(db, slot)).override).toEqual(choice(60));
  expect(await pendingCount(db)).toBeGreaterThan(0);
  expect(await sync(db, remote, settlePrograms)).toBeDefined();
});

it.each(['local', 'incoming'] as const)('the full review retains trained sets when choosing %s', async side => {
  const { remote, slot, tick } = await stagedBackup('offline');
  tick();
  await logSet(slot, { weight: 60, reps: 5 });
  const review = await previewTraining(db, remote);
  expect(review.blocked).toBeUndefined();
  expect(review.groups).toHaveLength(1);
  expect(review.groups[0]!.manualOnly).toBeUndefined();
  tick();
  expect(await finishFirst(db, remote, settlePrograms, { review, sides: [side] })).toBeUndefined();
  expect(await sync(peer, remote)).toBeUndefined();
  for (const phone of [db, peer]) {
    expect((await plan(phone, slot)).override).toEqual(choice(side === 'local' ? 60 : 80));
    expect(await phone.setLogs.count()).toBe(4);
    expect(await pendingCount(phone)).toBe(0);
  }
});

it.each([
  { side: 'local', clear: false }, { side: 'incoming', clear: false },
  { side: 'local', clear: true }, { side: 'incoming', clear: true },
] as const)('honors an older trained-week $side choice with a versioned backup (clear $clear)', async ({ side, clear }) => {
  const { remote, slot, tick, join } = await stagedBackup('offline', clear, side === 'local' ? 'incoming' : 'local');
  tick();
  await logSet(slot, { weight: 60, reps: 5 });
  const review = await previewTraining(db, remote);
  expect(review.blocked).toBeUndefined();
  expect(review.groups).toHaveLength(1);
  expect(review.groups[0]!.manualOnly).toBeUndefined();
  const previous = Math.max((await plan(peer, slot)).overrideAt!, (await plan(db, slot)).overrideAt!);
  tick();
  expect(await finishFirst(db, remote, settlePrograms, { review, sides: [side] })).toBeUndefined();
  await join(check);
  for (const phone of [db, check]) {
    const wanted = review.groups[0]!.sets[0]![side];
    const actual = await plan(phone, slot);
    expect(actual.goalWeight).toBe(wanted.goalWeight);
    expect(actual.override).toEqual(wanted.override);
    expect(actual.overrideAt).toBeGreaterThan(previous);
    expect(await phone.setLogs.count()).toBe(4);
    expect(await pendingCount(phone)).toBe(0);
  }
});

it('rolls the whole load back if settling a trained goal rewrites the reviewed target', async () => {
  const { remote, slot, tick, send } = await stagedBackup('offline');
  tick();
  await logSet(slot, { weight: 60, reps: 5 });
  const original = await plan(db, slot);
  const review = await previewTraining(db, remote);
  const confirm = vi.spyOn(remote, 'decide');
  tick();
  await expect(finishFirst(db, remote, async result => {
    await settlePrograms(result);
    await db.setPlans.update(slot, { goalWeight: 101 });
  }, { review, sides: ['incoming'] })).rejects.toThrow('goals or training changed');
  expect(confirm).not.toHaveBeenCalled();
  expect(send).not.toHaveBeenCalled();
  expect(await db.loadingNow()).toBeDefined();
  expect(await plan(db, slot)).toEqual(original);
  expect(await db.setLogs.count()).toBe(4);
  expect((await previewTraining(db, remote)).groups).toEqual(review.groups);
});

it.each(['local', 'incoming', 'copy'] as const)('the account runner can confirm its own staged review (%s)', async side => {
  const { remote, slot, ex, tick } = await stagedBackup('offline');
  if (side === 'copy') await db.exercises.update(ex, { name: 'My press', updatedAt: tick() });
  const review = await conflict(remote);
  expect(review.ordinary).toBeUndefined();
  expect(!!review.blocked).toBe(side === 'copy');
  await ordinary(remote, { review, sides: side === 'copy' ? 'copy' : [side] });
  expect(await db.loadingNow()).toBeUndefined();
  expect(await pendingCount(db)).toBe(0);
  expect(await db.programs.count()).toBe(side === 'copy' ? 2 : 1);
  expect((await plan(db, slot)).override).toEqual(choice(side === 'local' ? 60 : 80));
});

it('an incompatible legacy comparison can keep the whole program and never writes a goal decision', async () => {
  const { remote, slot, ex, tick, join } = await stagedBackup('offline');
  await db.exercises.update(ex, { name: 'Changed here', updatedAt: tick() });
  const review = await previewTraining(db, remote);
  expect(review.blocked).toBeTruthy();
  expect(review.copies).toHaveLength(1);
  const single = vi.spyOn(remote, 'decide'), batch = vi.spyOn(remote, 'decideAll');
  await expect(finishFirst(db, remote, settlePrograms, { review, sides: ['local'] })).rejects.toThrow();
  expect(await db.loadingNow()).toBeDefined();
  expect(await finishFirst(db, remote, settlePrograms, { review, sides: 'copy' })).toBeUndefined();
  expect(single).not.toHaveBeenCalled();
  expect(batch).not.toHaveBeenCalled();
  await join(check);
  for (const phone of [db, check]) {
    expect(await phone.programs.count()).toBe(2);
    expect((await plan(phone, slot)).override).toEqual(choice(80));
    const copy = (await phone.programs.toArray()).find(p => p.name === review.copies[0])!;
    expect(copy.id).toMatch(/^devcopy-/);
    const copied = await phone.setPlans.where('programId').equals(copy.id).toArray();
    expect(copied.find(p => p.week === 4 && p.setNumber === 1)?.override).toEqual(choice(60));
    expect(await pendingCount(phone)).toBe(0);
  }
});

if (process.env.WORKOUT_NATIVE_GOALS === '1') {
  it('a real SQLite replica and the browser agree on all space records after a goal conflict', async () => {
    const { runNative } = await import('./goal-draft/native');
    async function records(phone: LiftDB) {
      return Object.fromEntries(await Promise.all(RECORD_KINDS.map(async kind =>
        [kind, (await phone.recordTable(kind).toArray()).map(withoutSyncMark)] as const)));
    }
    async function known(clear: boolean) {
      const input = await fixture();
      const { remote, ex, slot, tick } = input;
      await peer.setPlans.put(explicit(await plan(peer, slot), clear ? undefined : choice(80), tick()));
      expect(await sync(peer, remote)).toBeUndefined();
      tick();
      for (const n of [1, 2, 3]) await logSet(ex + ':w1:s' + n, { weight: 45, reps: 12 });
      return input;
    }
    await runNative(['set', 'clear', 'multiple', 'trained-local', 'trained-remote',
      'trained-dated-local', 'trained-dated-remote', 'copy', 'push', 'pull'], async mode => {
      await resetPhones();
      const dated = mode.startsWith('trained-dated-');
      const newer = mode.endsWith('-local') ? 'incoming' : 'local';
      const scenario = mode === 'set' || mode === 'clear'
        ? await known(mode === 'clear') : await stagedBackup('offline', false, dated ? newer : undefined);
      const { remote, slot, ex, tick, join } = scenario;
      if (mode.startsWith('trained-')) {
        tick();
        await logSet(slot, { weight: 60, reps: 5 });
      }
      if (mode === 'multiple') await db.setPlans.update(ex + ':w3:s1', { override: choice(65), updatedAt: tick() });
      if (mode === 'copy') await db.exercises.update(ex, { name: 'Changed here', updatedAt: tick() });
      const confirmations = vi.spyOn(remote, 'decideAll');
      return {
        remote,
        fixture: { slot, at: tick(), records: await records(db),
          restored: dated && 'restored' in scenario ? scenario.restored : [] },
        async verify(snapshot) {
          expect(confirmations).toHaveBeenCalledTimes(dated || ['copy', 'set', 'clear'].includes(mode) ? 0 : 1);
          if (mode === 'multiple') expect(confirmations.mock.calls[0]![1]).toHaveLength(2);
          await join(check);
          expect(snapshot, mode).toEqual(JSON.parse(JSON.stringify(await records(check))));
          const settled = await plan(check, slot);
          const local = mode.endsWith('-local') || mode === 'push';
          expect(settled.override).toEqual(mode === 'clear' ? undefined : choice(local ? 60 : 80));
          if (dated) {
            expect(settled.goalWeight).toBe(local ? 50 : 45);
            expect(settled.overrideAt).toBeGreaterThan(Math.max((await plan(peer, slot)).overrideAt!, (await plan(db, slot)).overrideAt!));
          }
          if (mode !== 'copy' && !mode.startsWith('trained-')) expect(settled.goalWeight).toBe(50);
          expect(await check.setLogs.count()).toBe(mode.startsWith('trained-') ? 4 : 3);
          expect(await pendingCount(check)).toBe(0);
          if (mode === 'multiple') expect((await plan(check, ex + ':w3:s1')).override).toEqual(choice(65));
          if (mode === 'copy') {
            expect(await check.programs.count()).toBe(2);
            const duplicate = (await check.programs.toArray()).find(p => p.id.startsWith('devcopy-'))!;
            const copied = await check.setPlans.where('programId').equals(duplicate.id).toArray();
            expect(copied.find(p => p.week === 4 && p.setNumber === 1)?.override).toEqual(choice(60));
          }
        },
      };
    });
  }, 360_000);
}
