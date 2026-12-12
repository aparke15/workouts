import { beforeAll, describe, expect, it } from 'vitest';
import type { AccountKind, RecordKind } from '../db/db';
import { previousWeekKey, weekStartKey } from '../domain/checkIns';
import type { BaseRecord, ID } from '../domain/types';
import type { SpaceInfo } from './status';
import { FailingTrainerServer, TestServer } from './testRemote';
import { START_TIMEOUT_MS, asUser } from './testServer';
import { trainerView, type ClientOverview } from './trainerView';

/*
 * The trainer view against the real schema (ADR 0001): what a trainer reads of each client's
 * space, and of what the client shares, without loading the space.
 */

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);

const T = Date.now() - 60_000;
const rec = <K extends string>(kind: K, id: string, data: object) => ({ kind, id, data: { id, createdAt: T, updatedAt: T, ...data } as BaseRecord, updated_at: T });
const program = (id: string, name: string) => rec('programs', id, { name, weeks: 6, notes: '', isTemplate: false });
const state = (programId: string, status: string) => rec('programStates', `s-${programId}`, { programId, status });

/** A trainer with one client, and ways to write as each. */
async function client() {
  const { space, trainer, inviteCode } = await server.newSpace();
  const who = await server.newClient(inviteCode);
  return {
    space,
    trainer,
    client: who,
    view: trainerView(server.trainer(trainer)),
    writeSpace: (...rows: ReturnType<typeof rec<RecordKind>>[]) => server.remote(trainer, space).push(rows),
    writeAccount: (...rows: ReturnType<typeof rec<AccountKind>>[]) => server.accountRemote(who).push(rows),
    share: (what: 'body' | 'check_in', on = true) => asUser(server.pg, who, (tx) => tx.query(`select public.set_${what}_share($1, $2)`, [space, on])),
  };
}

const names = (entries: { program: { name: string }; status: string }[]) => entries.map((e) => [e.program.name, e.status]).sort();

describe('a client’s programs', () => {
  it('gives every program in the space with its state, without loading the space', async () => {
    const c = await client();
    await c.writeSpace(program('a', 'block a'), program('b', 'block b'), state('a', 'active'), state('b', 'inactive'));
    expect(names(await c.view.programs(c.space))).toEqual([
      ['block a', 'active'],
      ['block b', 'inactive'],
    ]);
  });

  it('drops a row that is not a sane record, and nothing throws', async () => {
    const c = await client();
    await c.writeSpace(program('a', 'block a'), state('a', 'active'));
    await server.ownerWrite(c.space, { kind: 'programs', id: 'junk', data: { id: 'junk', updatedAt: T, name: 42 }, updated_at: T });
    expect(names(await c.view.programs(c.space))).toEqual([['block a', 'active']]);
  });
});

describe('a client’s body weight', () => {
  const entry = (id: ID, date: string, weight: number) => rec('bodyEntries', id, { date, weight, unit: 'lb' });

  it('is nothing until the client shares it, then their checked entries', async () => {
    const c = await client();
    await c.writeAccount(entry('w1', '2026-12-01', 150), entry('w2', '2026-12-02', 149));
    await server.ownerWriteAccount(c.client, { kind: 'bodyEntries', id: 'junk', data: { id: 'junk', updatedAt: T, date: 'tuesday', unit: 'lb' }, updated_at: T });
    expect(await c.view.bodyEntries(c.space)).toEqual([]);

    await c.share('body');
    expect((await c.view.bodyEntries(c.space)).map((e) => [e.date, e.weight]).sort()).toEqual([
      ['2026-12-01', 150],
      ['2026-12-02', 149],
    ]);
  });
});

describe('the clients overview', () => {
  const NOW = Date.now();
  const DAY = 86400_000;
  const thisWeek = weekStartKey(NOW);
  const lastWeek = previousWeekKey(thisWeek);
  const checkIn = (weekStart: string, sleep: number) => rec('checkIns', `checkin-${weekStart}`, { weekStart, sleep });

  /** A trainer with one client per name, each in their own space. */
  async function trainerWith(...names: string[]) {
    const trainer = await server.newUser('trainer');
    const clients: { space: SpaceInfo; client: ID; writeAccount: (...rows: ReturnType<typeof rec<AccountKind>>[]) => Promise<unknown>; shareCheckIns: () => Promise<unknown> }[] = [];
    for (const name of names) {
      const space = await server.spaces(trainer).createSpace(name);
      const client = await server.newClient(space.inviteCode!);
      clients.push({
        space,
        client,
        writeAccount: (...rows) => server.accountRemote(client).push(rows),
        shareCheckIns: () => asUser(server.pg, client, (tx) => tx.query('select public.set_check_in_share($1, true)', [space.id])),
      });
    }
    return { trainer, clients, spaces: clients.map((c) => c.space), writeSpace: (space: SpaceInfo, ...rows: ReturnType<typeof rec<RecordKind>>[]) => server.remote(trainer, space.id).push(rows) };
  }

  it("shows each client's check-in: this week's, else last week's, 'none', or 'not shared'", async () => {
    const t = await trainerWith('ann', 'bob', 'cat', 'dee');
    const [ann, bob, cat, dee] = t.clients as [typeof t.clients[0], typeof t.clients[0], typeof t.clients[0], typeof t.clients[0]];
    await ann.writeAccount(checkIn(lastWeek, 2), checkIn(thisWeek, 4));
    await ann.shareCheckIns();
    await bob.writeAccount(checkIn(thisWeek, 5)); // doesn't share
    await cat.shareCheckIns(); // shares, has none
    await dee.writeAccount(checkIn(lastWeek, 3));
    await dee.shareCheckIns();

    const out = await trainerView(server.trainer(t.trainer)).overview(t.spaces, NOW);
    expect(out.map((o) => o.space.id)).toEqual(t.spaces.map((s) => s.id));
    const [a, b, c, d] = out.map((o) => o.checkIn);
    expect(a).toMatchObject({ c: { weekStart: thisWeek, sleep: 4 }, thisWeek: true });
    expect(b).toBe('not shared');
    expect(c).toBe('none');
    expect(d).toMatchObject({ c: { weekStart: lastWeek, sleep: 3 }, thisWeek: false });
  });

  it('sums each client up from their programs, workouts and logged sets, dropping rows that are not sane', async () => {
    const t = await trainerWith('ann');
    const space = t.spaces[0]!;
    const daysAgo = (n: number) => NOW - n * DAY;
    const dayStart = (t: number) => new Date(new Date(t).getFullYear(), new Date(t).getMonth(), new Date(t).getDate()).getTime();
    await t.writeSpace(
      space,
      program('p', 'block a'),
      state('p', 'active'),
      rec('days', 'd', { programId: 'p', name: 'day a', order: 0, type: 'strength' }),
      rec('exercises', 'e', {
        programId: 'p',
        dayId: 'd',
        name: 'squat',
        order: 0,
        metric: 'weight_reps',
        repRange: '8-12',
        defaultSets: 3,
        progression: { type: 'none', increment: 0, unit: 'lb' },
        restSeconds: 90,
        weekSetCounts: {},
        activeFromWeek: 1,
      }),
      // A finished workout a day ago, and a set logged on its own (week 2, no workout) two days ago.
      rec('workouts', 'w', { programId: 'p', dayId: 'd', week: 1, startedAt: daysAgo(1) - 3600_000, endedAt: daysAgo(1), activeMs: 3600_000 }),
      rec('setLogs', 'l', { programId: 'p', exerciseId: 'e', setPlanId: 'sp', week: 2, date: daysAgo(2), done: true, actualWeight: 100, actualReps: 10 }),
    );
    // Not sane, though each would count if it got through: an active program named 42, and a workout three days ago in week 0.
    await t.writeSpace(space, state('junk', 'active'));
    await server.ownerWrite(space.id, { kind: 'programs', id: 'junk', data: { id: 'junk', updatedAt: T, name: 42, weeks: 6, notes: '', isTemplate: false }, updated_at: T });
    await server.ownerWrite(space.id, {
      kind: 'workouts',
      id: 'bad',
      data: { id: 'bad', updatedAt: T, programId: 'p', dayId: 'd', week: 0, startedAt: daysAgo(3) - 3600_000, endedAt: daysAgo(3), activeMs: 3600_000 },
      updated_at: T,
    });

    const [o] = await trainerView(server.trainer(t.trainer)).overview(t.spaces, NOW);
    expect(o!.summary).toBeDefined();
    expect(o!.summary!.active).toEqual([{ name: 'block a', type: 'strength' }]);
    expect(o!.summary!.lastTrained).toBe(dayStart(daysAgo(1)));
    expect(o!.summary!.weeks.reduce((a, b) => a + b, 0)).toBe(2);
  });

  it("leaves out only the summary of a client whose space can't be read", async () => {
    const t = await trainerWith('ann', 'bob', 'cat');
    for (const s of t.spaces) await t.writeSpace(s, program('p', `${s.name}'s block`), state('p', 'active'));
    await t.clients[1]!.shareCheckIns();
    const failing = new FailingTrainerServer(server.trainer(t.trainer));
    failing.spaceRecordsFails.add(t.spaces[1]!.id);

    const out = await trainerView(failing).overview(t.spaces, NOW);
    expect(out.map((o) => o.summary?.active.map((a) => a.name))).toEqual([["ann's block"], undefined, ["cat's block"]]);
    expect(out.map((o) => o.checkIn)).toEqual(['not shared', 'none', 'not shared']);
  });

  it("tells of each card as soon as it's complete, not waiting for the others, a failed one too", async () => {
    const t = await trainerWith('ann', 'bob', 'cat');
    await t.writeSpace(t.spaces[2]!, program('p', "cat's block"), state('p', 'active'));
    await t.clients[2]!.writeAccount(checkIn(thisWeek, 4));
    await t.clients[2]!.shareCheckIns();
    const inner = server.trainer(t.trainer);
    const failing = new FailingTrainerServer(inner);
    failing.spaceRecordsFails.add(t.spaces[1]!.id);
    // Ann's space is slow to answer.
    let answer = () => {};
    const slow = new Promise<void>((r) => (answer = r));
    const view = trainerView({
      spaceRecords: async (space, kinds, since) => {
        if (space === t.spaces[0]!.id) await slow;
        return failing.spaceRecords(space, kinds, since);
      },
      sharedBodyEntries: (space) => inner.sharedBodyEntries(space),
      sharedCheckIns: (since) => inner.sharedCheckIns(since),
    });

    const heard: ClientOverview[] = [];
    const all = view.overview(t.spaces, NOW, (o) => heard.push(o));
    await expect.poll(() => heard.map((o) => o.space.name).sort()).toEqual(['bob', 'cat']);
    // Whole cards: the check-in is on them already.
    const of = (name: string) => heard.find((o) => o.space.name === name)!;
    expect(of('bob').summary).toBeUndefined();
    expect(of('cat').checkIn).toMatchObject({ c: { sleep: 4 } });

    answer();
    const out = await all;
    expect(out.map((o) => o.space.name)).toEqual(['ann', 'bob', 'cat']);
    expect(heard).toHaveLength(3);
    expect(out).toEqual(expect.arrayContaining(heard));
  });

  it("gives no check-in on any card when check-ins can't be read, rather than 'not shared'", async () => {
    const t = await trainerWith('ann', 'bob');
    await t.clients[0]!.writeAccount(checkIn(thisWeek, 4));
    await t.clients[0]!.shareCheckIns();
    for (const s of t.spaces) await t.writeSpace(s, program('p', `${s.name}'s block`), state('p', 'active'));
    const failing = new FailingTrainerServer(server.trainer(t.trainer));
    failing.sharedCheckInsFails = true;

    const out = await trainerView(failing).overview(t.spaces, NOW);
    expect(out.map((o) => o.checkIn)).toEqual([undefined, undefined]);
    expect(out.every((o) => 'checkIn' in o === false)).toBe(true);
    expect(out.map((o) => o.summary?.active.map((a) => a.name))).toEqual([["ann's block"], ["bob's block"]]);
  });
});
