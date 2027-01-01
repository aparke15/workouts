import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import type { PGlite } from '@electric-sql/pglite';
import { randomUUID } from 'node:crypto';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import goalMerge from '../../fixtures/replication/goal-merge.json' with { type: 'json' };
import { mergePlans } from '../domain/goalMerge';
import { ACCOUNT_KINDS, CLIENT_WRITABLE, RECORD_KINDS, TRAINER_UNWRITABLE } from '../domain/kinds';
import type { SetPlan } from '../domain/types';
import { db } from '../db/db';
import { startWorkoutTemplate } from '../db/oneOff';
import { WORKOUT_TEMPLATES } from '../db/workoutTemplates';
import { asUser, START_TIMEOUT_MS, forgetGoalTimes, schemaSql, startServer } from './testServer';

/*
 * Runs supabase/schema.sql against a real Postgres (PGlite) with a minimal stand-in for
 * Supabase's auth schema and roles (testServer.ts), then checks membership, RLS and last-write-wins.
 */

const ME = '00000000-0000-0000-0000-000000000001';
const HER = '00000000-0000-0000-0000-000000000002';
const STRANGER = '00000000-0000-0000-0000-000000000003';
const OTHER = '00000000-0000-0000-0000-000000000004';

let pg: PGlite;

async function as<T>(user: string, fn: () => Promise<T>): Promise<T> {
  await pg.query(`select set_config('request.jwt.claim.sub', $1, false)`, [user]);
  await pg.exec('set role authenticated');
  try {
    return await fn();
  } finally {
    await pg.exec('reset role');
  }
}

type Row = { kind: string; id: string; data: object; updated_at: number };

/** A well-formed row: the record's own id and updatedAt match the row's. */
const rec = (kind: string, id: string, v: number, updated_at: number, extra: object = {}): Row => ({ kind, id, data: { id, updatedAt: updated_at, v, ...extra }, updated_at });

/** Returns the ids that lost, with the stored winner's value. */
const push = (space: string, rows: Row[]) =>
  pg
    .query<{ id: string; data: { v: number } }>('select * from public.push_records($1, $2::jsonb)', [space, JSON.stringify(rows)])
    .then((r) => Object.fromEntries(r.rows.map((x) => [x.id, x.data.v ?? null])));

const pull = (space: string, after: number) =>
  pg
    .query<{ id: string; data: { v: number; name?: string; notes?: string; weekSetCounts?: object; deletedAt?: number }; rev: string }>(
      'select id, data, rev from public.records where space_id = $1 and rev > $2 order by rev',
      [space, after],
    )
    .then((r) => r.rows);

type Returned = { kind: string; id: string; data: { updatedAt?: number }; updated_at: string | number; rev: string | number | null; refused: string | null };
/** Everything push_records returns: lost rows (the stored winner) and refused ones (as sent). */
const pushAll = (space: string, rows: object[]) =>
  pg.query<Returned>('select * from public.push_records($1, $2::jsonb)', [space, JSON.stringify(rows)]).then((r) => r.rows);
const refusals = (rows: Returned[]) => Object.fromEntries(rows.filter((r) => r.refused).map((r) => [r.id, r.refused]));

const join = (user: string, code: string) => as(user, () => pg.query<{ id: string; role: string; invite_code: string | null; members: number }>('select * from public.join_space($1)', [code]));
const nowMs = () => Date.now();

let space = '';

beforeAll(async () => {
  pg = await startServer();
  await pg.exec(`insert into auth.users values ('${ME}', 'me@example.test'), ('${HER}', 'her@example.test'), ('${STRANGER}', null), ('${OTHER}', null)`);
  await pg.exec(schemaSql()); // re-runnable
}, START_TIMEOUT_MS);

describe('supabase schema', () => {
  it('lets each account pick its type once, and only trainers add clients', async () => {
    expect((await as(OTHER, () => pg.query<{ t: string | null }>('select public.my_account_type() as t'))).rows[0]!.t).toBeNull();
    await expect(as(OTHER, () => pg.query(`select * from public.create_space('nope')`))).rejects.toThrow(/only trainer accounts/);
    await as(OTHER, () => pg.query(`select public.set_account_type('individual')`));
    // It can't be changed afterwards.
    const again = await as(OTHER, () => pg.query<{ t: string }>(`select public.set_account_type('trainer') as t`));
    expect(again.rows[0]!.t).toBe('individual');
    await expect(as(OTHER, () => pg.query(`select * from public.create_space('nope')`))).rejects.toThrow(/only trainer accounts/);
    // Personal spaces are for everyone.
    await as(OTHER, () => pg.query(`select * from public.create_space('mine', true)`));
    await as(ME, () => pg.query(`select public.set_account_type('trainer')`));
  });

  it('makes the creator the trainer and lets one client join with a long invite code', async () => {
    const s = await as(ME, () =>
      pg.query<{ id: string; invite_code: string; invite_expires_at: Date; role: string; trainer_email: string; personal: boolean }>(`select * from public.create_space('anna')`),
    );
    const row = s.rows[0]!;
    space = row.id;
    expect(row).toMatchObject({ role: 'trainer', trainer_email: 'me@example.test', personal: false });
    expect(row.invite_code).toMatch(/^[0-9a-f]{16}$/);
    expect(new Date(row.invite_expires_at).getTime()).toBeGreaterThan(Date.now() + 13 * 86400_000);
    // Typed with dashes and capitals is fine.
    const typed = row.invite_code.toUpperCase().replace(/(.{4})(?!$)/g, '$1-');
    const joined = await join(HER, typed);
    expect(joined.rows[0]).toMatchObject({ role: 'client', invite_code: null, members: 2 });
    // Joining again (a second phone) is fine; a second client is not.
    await join(HER, row.invite_code);
    await expect(join(STRANGER, row.invite_code)).rejects.toThrow(/already been used/);
    expect((await join(STRANGER, 'nope')).rows).toEqual([]);
    const mine = await as(HER, () => pg.query<{ id: string; role: string }>('select * from public.my_spaces()'));
    expect(mine.rows).toEqual([expect.objectContaining({ id: space, role: 'client' })]);
  });

  it('makes one personal space per account that nobody can join', async () => {
    const a = await as(ME, () => pg.query<{ id: string; invite_code: string | null }>(`select * from public.create_space('my programs', true)`));
    const b = await as(ME, () => pg.query<{ id: string }>(`select * from public.create_space('again', true)`));
    expect(b.rows[0]!.id).toBe(a.rows[0]!.id);
    expect(a.rows[0]!.invite_code).toBeNull();
    const code = (await pg.query<{ invite_code: string }>('select invite_code from public.spaces where id = $1', [a.rows[0]!.id])).rows[0]!.invite_code;
    expect((await join(OTHER, code)).rows).toEqual([]);
    const mine = await as(ME, () => pg.query<{ name: string; personal: boolean }>('select * from public.my_spaces()'));
    expect(mine.rows.map((r) => [r.name, r.personal])).toEqual([
      ['my programs', true],
      ['anna', false],
    ]);
  });

  it('lets clients log sets and add exercises but not change programs', async () => {
    await expect(as(HER, () => push(space, [rec('programs', 'px', 1, 1)]))).rejects.toThrow(/only the trainer/); // not one that doesn't exist
    await expect(as(HER, () => push(space, [rec('setLogs', 'l', 1, 1), rec('spaces', 's', 1, 1)]))).rejects.toThrow(/only the trainer/);
    // A new day of a program is refused on its own; the rest lands.
    expect(refusals(await as(HER, () => pushAll(space, [rec('setLogs', 'l', 1, 1), rec('days', 'd', 1, 1, { programId: 'block' })])))).toEqual({ d: 'only the trainer can change programs' });
    expect(await as(HER, () => push(space, [rec('setLogs', 'l', 1, 1), rec('setPlans', 'sp', 1, 1), rec('workouts', 'w', 1, 1), rec('exercises', 'e', 1, 1), rec('exerciseNotes', 'n', 1, 1)]))).toEqual({});
  });

  it("keeps a client's workout notes theirs: the trainer replies instead, and only the trainer replies", async () => {
    // A client can't write a reply: the whole push is refused, as for other trainer kinds.
    await expect(as(HER, () => push(space, [rec('setLogs', 'l2', 1, 1), rec('noteReplies', 'sq:w1:reply', 1, 1)]))).rejects.toThrow(/only the trainer/);
    expect(await as(HER, () => push(space, [rec('exerciseNotes', 'sq:w1:note', 1, 5, { text: 'knee hurt' })]))).toEqual({});
    // The trainer logging for the client: the sets land, the note (new or a rewrite of hers) is refused on its own.
    const back = await as(ME, () =>
      pushAll(space, [rec('setLogs', 'l3', 1, 6), rec('exerciseNotes', 'sq:w1:note', 2, 6, { text: 'HACKED' }), rec('exerciseNotes', 'sq:w2:note', 1, 6), rec('noteReplies', 'sq:w1:reply', 1, 6, { text: 'go lighter' })]),
    );
    expect(refusals(back)).toEqual({ 'sq:w1:note': 'only your client writes their workout notes', 'sq:w2:note': 'only your client writes their workout notes' });
    const stored = await as(HER, () => pull(space, 0));
    expect(stored.find((r) => r.id === 'sq:w1:note')!.data).toMatchObject({ v: 1, text: 'knee hurt' });
    expect(stored.map((r) => r.id)).toEqual(expect.arrayContaining(['l3', 'sq:w1:reply']));
    expect(stored.map((r) => r.id)).not.toContain('sq:w2:note');
    // In the trainer's personal space the notes are theirs.
    const mine = (await as(ME, () => pg.query<{ id: string; personal: boolean }>('select * from public.my_spaces()'))).rows.find((r) => r.personal)!.id;
    expect(refusals(await as(ME, () => pushAll(mine, [rec('exerciseNotes', 'bench:w1:note', 1, 7)])))).toEqual({});
  });

  it("lets a client change only the set counts of the trainer's exercises (not its name or notes), and fully edit its own", async () => {
    await as(ME, () => push(space, [rec('exercises', 'squat', 1, 10, { name: 'squat', defaultSets: 3, weekSetCounts: {}, notes: 'brace first' })]));
    // A rename, new notes (and a bogus set count change) from the client: only the set counts land.
    const lost = await as(HER, () => push(space, [rec('exercises', 'squat', 2, 20, { name: 'HACKED', notes: 'HACKED', defaultSets: 99, weekSetCounts: { 2: 4 } })]));
    expect(lost).toEqual({ squat: 1 });
    const stored = (await as(ME, () => pull(space, 0))).find((r) => r.id === 'squat')!.data;
    expect(stored).toMatchObject({ name: 'squat', notes: 'brace first', v: 1, weekSetCounts: { 2: 4 }, updatedAt: 20 });
    // Its own exercise (added mid-workout) it can change freely.
    await as(HER, () => push(space, [rec('exercises', 'curl', 1, 30, { name: 'curl' })]));
    expect(await as(HER, () => push(space, [rec('exercises', 'curl', 2, 40, { name: 'hammer curl' })]))).toEqual({});
    // The trainer can still edit everything.
    expect(await as(ME, () => push(space, [rec('exercises', 'squat', 3, 50, { name: 'front squat' })]))).toEqual({});
  });

  it('lets a client keep one-off workouts: the one-offs program and its days, but no other day', async () => {
    await as(ME, () => push(space, [rec('programs', 'strength', 1, 10, { name: 'strength', weeks: 4 }), rec('days', 'legs', 1, 10, { programId: 'strength', name: 'legs' })]));
    const oneOff = { programId: 'one-offs', name: 'hotel gym' };
    expect(await as(HER, () => push(space, [rec('programs', 'one-offs', 1, 20, { name: 'one-off', weeks: 1 }), rec('days', 'trip', 1, 20, oneOff)]))).toEqual({});
    // Hers to rename or discard.
    expect(await as(HER, () => push(space, [rec('days', 'trip', 2, 30, { ...oneOff, name: 'hotel', deletedAt: 30 })]))).toEqual({});
    // Not the trainer's days, even moved into the one-offs program: a change gets the stored day back, a new one is refused.
    const back = await as(HER, () => pushAll(space, [rec('days', 'legs', 2, 40, { ...oneOff, name: 'HACKED' }), rec('days', 'new', 1, 40, { programId: 'strength', name: 'HACKED' })]));
    expect(refusals(back)).toEqual({ new: 'only the trainer can change programs' });
    expect(back.find((r) => r.id === 'legs')).toMatchObject({ refused: null, data: { name: 'legs', programId: 'strength', updatedAt: 10 } });
    // Nor one-off days moved out into a program.
    expect(await as(HER, () => push(space, [rec('days', 'trip', 3, 50, { programId: 'strength', name: 'moved' })]))).toEqual({ trip: 2 });
    const days = (await as(ME, () => pull(space, 0))).filter((r) => ['legs', 'new', 'trip'].includes(r.id)).map((r) => [r.id, r.data.v]);
    expect(days).toEqual([
      ['legs', 1],
      ['trip', 2],
    ]);
  });

  it('takes everything a client starting a workout template writes', async () => {
    const dayId = await startWorkoutTemplate(WORKOUT_TEMPLATES.find((t) => t.id === 'one-kettlebell')!, 'lb');
    const rows: Row[] = [];
    for (const kind of ['programs', 'days', 'exercises', 'setPlans'] as const) {
      for (const r of await db[kind].toArray()) {
        const { dirty: _, ...data } = r as typeof r & { dirty?: number };
        rows.push({ kind, id: r.id, data, updated_at: r.updatedAt });
      }
    }
    // Nothing is refused. Only the one-offs program comes back: the space has had one since the test above, and keeps it.
    expect((await as(HER, () => pushAll(space, rows))).map((r) => [r.id, r.refused])).toEqual([['one-offs', null]]);
    const stored = new Map((await as(ME, () => pull(space, 0))).map((r) => [r.id, r.data]));
    expect(rows.every((r) => stored.has(r.id))).toBe(true);
    expect(stored.get(dayId)).toMatchObject({ programId: 'one-offs', name: 'one kettlebell', notes: expect.stringContaining('press 6 times') });
  });

  it('lets a client choose program states, and lengthen a program but change nothing else about it', async () => {
    await as(ME, () => push(space, [rec('programs', 'block', 1, 10, { name: 'block', weeks: 6, notes: '' })]));
    // States: active, up next, ended. Either side can write them.
    expect(await as(HER, () => push(space, [rec('programStates', 'block', 1, 11, { programId: 'block', status: 'active' })]))).toEqual({});
    expect(await as(ME, () => push(space, [rec('programStates', 'block', 2, 12, { programId: 'block', status: 'ended', endedAt: 12 })]))).toEqual({});
    // A cycle: longer, with the cycle length. A rename riding along is dropped.
    const lost = await as(HER, () => push(space, [rec('programs', 'block', 2, 20, { name: 'HACKED', weeks: 12, cycleWeeks: 6, notes: 'x' })]));
    expect(lost).toEqual({ block: 1 });
    let stored = (await as(ME, () => pull(space, 0))).find((r) => r.id === 'block' && (r.data as { name?: string }).name)!.data;
    expect(stored).toMatchObject({ name: 'block', v: 1, weeks: 12, cycleWeeks: 6, updatedAt: 20 });
    // Never shorter, never past 104 weeks, and the cycle length stays as first set.
    await as(HER, () => push(space, [rec('programs', 'block', 3, 30, { weeks: 2, cycleWeeks: 1 })]));
    await as(HER, () => push(space, [rec('programs', 'block', 4, 40, { weeks: 900 })]));
    stored = (await as(ME, () => pull(space, 0))).find((r) => r.id === 'block' && (r.data as { name?: string }).name)!.data;
    expect(stored).toMatchObject({ name: 'block', weeks: 104, cycleWeeks: 6 });
  });

  it('gives changes dated ahead the server time, and sends a far-future one back', async () => {
    // A far-future timestamp would win every later conflict, locking the record.
    const before = nowMs();
    const [back] = await as(HER, () => pushAll(space, [rec('setLogs', 'f', 1, nowMs() + 86400_000)]));
    const t = Number(back!.updated_at);
    expect(t).toBeGreaterThanOrEqual(before);
    expect(t).toBeLessThanOrEqual(nowMs());
    expect(back).toMatchObject({ id: 'f', refused: null, data: { updatedAt: t } });
    // Within the hour is a clock that's a little off: it's kept as sent.
    expect(await as(HER, () => push(space, [rec('setLogs', 'f', 1, nowMs() + 60_000)]))).toEqual({});
  });

  it('refuses malformed and oversized records one at a time, and the rest of the push lands', async () => {
    const back = await as(ME, () =>
      pushAll(space, [
        { kind: 'days', id: 'd-other', data: { id: 'other', updatedAt: 1 }, updated_at: 1 },
        { kind: 'days', id: 'd-time', data: { id: 'd-time', updatedAt: 2 }, updated_at: 1 },
        { kind: 'days', id: 'd-none', data: { id: 'd-none' }, updated_at: 1 },
        rec('days', 'x'.repeat(101), 1, 1),
        rec('days', 'big', 1, 1, { notes: 'x'.repeat(100_001) }),
        rec('days', 'fine', 1, 1),
      ]),
    );
    expect(refusals(back)).toEqual({ 'd-other': 'invalid', 'd-time': 'invalid', 'd-none': 'invalid', ['x'.repeat(101)]: 'invalid', big: 'too large' });
    // Refused rows come back as sent, and none of them was stored.
    expect(back.find((r) => r.id === 'big')!.data).toMatchObject({ id: 'big', updatedAt: 1 });
    const stored = (await as(ME, () => pull(space, 0))).map((r) => r.id);
    expect(stored).toContain('fine');
    expect(stored.filter((id) => id.startsWith('d-') || id === 'big')).toEqual([]);
  });

  it('refuses oversized pushes and rows no app sends as a whole', async () => {
    await expect(as(ME, () => push(space, [{ kind: 'days', id: null, data: {}, updated_at: 1 } as never]))).rejects.toThrow(/invalid record/);
    await expect(as(ME, () => push(space, Array.from({ length: 501 }, (_, i) => rec('days', `n${i}`, 1, 1))))).rejects.toThrow(/too many records/);
    await expect(as(ME, () => pg.query(`select * from public.push_records($1, '{}'::jsonb)`, [space]))).rejects.toThrow(/must be a list/);
  });

  it('keeps the newest write per record and pulls by revision', async () => {
    expect(await as(ME, () => push(space, [rec('programs', 'p1', 1, 100)]))).toEqual({});
    // Older write loses; newer wins; duplicates in one push keep the newest.
    expect(await as(ME, () => push(space, [rec('programs', 'p1', 0, 50)]))).toEqual({ p1: 1 });
    expect(await as(ME, () => push(space, [rec('programs', 'p1', 2, 200), rec('programs', 'p1', 3, 300), rec('days', 'd1', 1, 300)]))).toEqual({});
    const rows = await as(ME, () => pull(space, 0));
    expect(Object.fromEntries(rows.filter((r) => ['p1', 'd1'].includes(r.id)).map((r) => [r.id, r.data.v]))).toEqual({ p1: 3, d1: 1 });
    const cursor = Math.max(...rows.map((r) => Number(r.rev)));
    expect(await as(ME, () => pull(space, cursor))).toEqual([]);
    // Re-pushing the same thing is a no-op and doesn't bump the revision.
    expect(await as(ME, () => push(space, [rec('days', 'd1', 1, 300)]))).toEqual({});
    expect(await as(ME, () => pull(space, cursor))).toEqual([]);
  });

  it('breaks updatedAt ties the same way whichever order they arrive in', async () => {
    await as(ME, () => push(space, [rec('setLogs', 't', 1, 500)]));
    const lost = await as(HER, () => push(space, [rec('setLogs', 't', 2, 500)]));
    const a = (await as(ME, () => pull(space, 0))).find((r) => r.id === 't')!.data.v;
    // Whoever lost the tie is told the winner.
    if (a === 1) expect(lost).toEqual({ t: 1 });
    else expect(lost).toEqual({});
    const lost2 = await as(ME, () => push(space, [rec('setLogs', 't', 1, 500)]));
    const b = (await as(ME, () => pull(space, 0))).find((r) => r.id === 't')!.data.v;
    expect(a).toBe(b);
    expect(lost2).toEqual(a === 1 ? {} : { t: 2 });
  });

  it('keeps strangers out, and only the records table is readable at all', async () => {
    expect((await as(STRANGER, () => pull(space, 0))).length).toBe(0);
    await expect(as(STRANGER, () => push(space, [rec('days', 'x', 1, 1)]))).rejects.toThrow(/not a member/);
    // Members can't read the tables behind the functions either (invite codes, member lists).
    for (const t of ['spaces', 'space_members', 'profiles', 'join_attempts']) {
      await expect(as(HER, () => pg.query(`select * from public.${t}`))).rejects.toThrow(/permission denied/);
    }
    // Direct writes are refused even for members.
    await expect(as(ME, () => pg.query(`insert into public.records (space_id, kind, id, data, updated_at, rev) values ($1, 'days', 'y', '{}', 1, 1)`, [space]))).rejects.toThrow(/permission denied/);
    await expect(as(ME, () => push(space, [rec('bogus', 'z', 1, 1)]))).rejects.toThrow(/check constraint/);
    // Helpers aren't callable.
    await expect(as(ME, () => pg.query('select public.fresh_invite_code()'))).rejects.toThrow(/permission denied/);
  });

  it('limits wrong invite codes to 10 an hour', async () => {
    await pg.query('delete from public.join_attempts');
    for (let i = 0; i < 10; i++) expect((await join(OTHER, `${'0'.repeat(15)}${i}`)).rows).toEqual([]);
    await expect(join(OTHER, '0000000000000000')).rejects.toThrow(/too many wrong codes/);
    await pg.query('delete from public.join_attempts');
  });

  it('expires invite codes, and the trainer can make a new one', async () => {
    await pg.query('delete from public.join_attempts');
    await as(ME, () => pg.query(`select * from public.create_space('bo')`));
    const bo = (await as(ME, () => pg.query<{ id: string; invite_code: string }>(`select * from public.my_spaces() where name = 'bo'`))).rows[0]!;
    await pg.query(`update public.spaces set invite_expires_at = now() - interval '1 minute' where id = $1`, [bo.id]);
    await expect(join(OTHER, bo.invite_code)).rejects.toThrow(/expired/);
    await expect(as(OTHER, () => pg.query('select * from public.new_invite_code($1)', [bo.id]))).rejects.toThrow(/only the trainer/);
    const fresh = (await as(ME, () => pg.query<{ invite_code: string }>('select * from public.new_invite_code($1)', [bo.id]))).rows[0]!.invite_code;
    expect(fresh).not.toBe(bo.invite_code);
    expect((await join(OTHER, bo.invite_code)).rows).toEqual([]);
    expect((await join(OTHER, fresh)).rows[0]).toMatchObject({ role: 'client' });
    await pg.query('delete from public.join_attempts');
  });

  it('lets a client leave and a trainer remove a client; either way the old code dies', async () => {
    const bo = (await as(ME, () => pg.query<{ id: string; invite_code: string }>(`select * from public.my_spaces() where name = 'bo'`))).rows[0]!;
    await expect(as(ME, () => pg.query('select public.leave_space($1)', [bo.id]))).rejects.toThrow(/only a client/);
    await as(OTHER, () => pg.query('select public.leave_space($1)', [bo.id]));
    expect((await as(OTHER, () => pg.query(`select * from public.my_spaces() where id = $1`, [bo.id]))).rows).toEqual([]);
    const code = (await as(ME, () => pg.query<{ invite_code: string; members: number }>(`select * from public.my_spaces() where id = $1`, [bo.id]))).rows[0]!;
    expect(code.members).toBe(1);
    expect(code.invite_code).not.toBe(bo.invite_code);
    await join(OTHER, code.invite_code);
    await expect(as(OTHER, () => pg.query('select * from public.remove_client($1)', [bo.id]))).rejects.toThrow(/only the trainer/);
    const after = (await as(ME, () => pg.query<{ members: number }>('select * from public.remove_client($1)', [bo.id]))).rows[0]!;
    expect(after.members).toBe(1);
    expect((await as(OTHER, () => pull(bo.id, 0))).length).toBe(0);
    await as(ME, () => pg.query('select public.delete_space($1)', [bo.id]));
    expect((await pg.query('select 1 from public.spaces where id = $1', [bo.id])).rows).toEqual([]);
  });

  describe('leaving and deleting by operation (depart_space)', () => {
    type Mine = { id: string; invite_code: string; membership: string; members: number };
    const mine = async (user: string, id: string) => (await as(user, () => pg.query<Mine>('select * from public.my_spaces() where id = $1', [id]))).rows[0];
    const depart = (user: string, operation: string, action: string, id: string, membership: string) =>
      as(user, () => pg.query<{ operation: string; accepted: boolean }>('select * from public.depart_space($1, $2, $3, $4)', [operation, action, id, membership])).then((r) => {
        expect(r.rows).toEqual([{ operation, accepted: r.rows[0]!.accepted }]);
        return r.rows[0]!.accepted;
      });
    let kit: Mine;
    let stay = '';
    const rejoin = async () => {
      await join(OTHER, (await mine(ME, kit.id))!.invite_code);
      stay = (await mine(OTHER, kit.id))!.membership;
    };

    beforeEach(async () => {
      await pg.query('delete from public.join_attempts');
      kit = (await as(ME, () => pg.query<Mine>(`select * from public.create_space('kit')`))).rows[0]!;
      await rejoin();
      return async () => {
        await pg.query('delete from public.spaces where id = $1', [kit.id]);
        await pg.query('delete from public.departures');
        await pg.query('delete from public.join_attempts');
      };
    });

    it('answers a repeated leave the same way, and never acts on a later stay', async () => {
      const op = randomUUID();
      const code = (await mine(ME, kit.id))!.invite_code;
      expect(await depart(OTHER, op, 'leave', kit.id, stay)).toBe(true);
      expect(await mine(OTHER, kit.id)).toBeUndefined();
      expect((await join(OTHER, code)).rows).toEqual([]);
      const old = stay;
      await rejoin();
      expect(stay).not.toBe(old);
      const fresh = (await mine(ME, kit.id))!.invite_code;
      expect(await depart(OTHER, op, 'leave', kit.id, old)).toBe(true);
      expect(await depart(OTHER, randomUUID(), 'leave', kit.id, old)).toBe(true);
      // Used again for something else, an operation does nothing.
      expect(await depart(OTHER, op, 'leave', kit.id, stay)).toBe(false);
      expect((await mine(OTHER, kit.id))!.membership).toBe(stay);
      expect((await mine(ME, kit.id))!.invite_code).toBe(fresh);
      // The schema can be run again without changing anyone's stay or answer.
      await pg.exec(schemaSql());
      expect((await mine(OTHER, kit.id))!.membership).toBe(stay);
      expect(await depart(OTHER, op, 'leave', kit.id, old)).toBe(true);
    });

    it('tells a second device that asks at once that it is done, and changes the code only once', async () => {
      const [a, b] = [randomUUID(), randomUUID()];
      expect(await depart(OTHER, a, 'leave', kit.id, stay)).toBe(true);
      const code = (await mine(ME, kit.id))!.invite_code;
      expect(await depart(OTHER, b, 'leave', kit.id, stay)).toBe(true);
      expect((await mine(ME, kit.id))!.invite_code).toBe(code);
      expect((await pg.query('select operation from public.departures')).rows).toEqual([{ operation: a }]);
    });

    it('deletes a client space once; the answer outlives the space', async () => {
      const op = randomUUID();
      const { membership } = (await mine(ME, kit.id))!;
      expect(await depart(ME, op, 'deleteSpace', kit.id, membership)).toBe(true);
      expect((await pg.query('select 1 from public.spaces where id = $1', [kit.id])).rows).toEqual([]);
      expect(await depart(ME, op, 'deleteSpace', kit.id, membership)).toBe(true);
      // The client asking to leave what's gone already is refused, and has nothing left there.
      expect(await depart(OTHER, randomUUID(), 'leave', kit.id, stay)).toBe(false);
      expect(await mine(OTHER, kit.id)).toBeUndefined();
    });

    it("refuses the wrong role, a personal space, another stay and someone else's operation", async () => {
      const op = randomUUID();
      const trainer = (await mine(ME, kit.id))!.membership;
      expect(await depart(OTHER, op, 'deleteSpace', kit.id, stay)).toBe(false);
      expect(await depart(ME, op, 'leave', kit.id, trainer)).toBe(false);
      expect(await depart(ME, op, 'deleteSpace', kit.id, stay)).toBe(false);
      const own = (await as(ME, () => pg.query<Mine>(`select * from public.create_space('mine', true)`))).rows[0]!;
      expect(await depart(ME, op, 'deleteSpace', own.id, own.membership)).toBe(false);
      expect(await depart(ME, op, 'deleteSpace', kit.id, own.membership)).toBe(false);
      for (const user of [STRANGER, ME]) expect(await depart(user, op, 'leave', kit.id, stay)).toBe(false);
      expect((await mine(ME, kit.id))!.members).toBe(2);
      expect(await depart(OTHER, op, 'leave', kit.id, stay)).toBe(true);
      // Theirs now, and still nothing to anyone who has the ids.
      for (const user of [STRANGER, ME]) expect(await depart(user, op, 'leave', kit.id, stay)).toBe(false);
      for (const user of [OTHER, ME]) await expect(as(user, () => pg.query('select * from public.departures'))).rejects.toThrow(/permission denied/);
      await expect(depart(OTHER, op, 'sell', kit.id, stay)).rejects.toThrow(/invalid request/);
    });

    it('keeps a refusal after a removal, even once they are back', async () => {
      const op = randomUUID();
      const code = (await mine(ME, kit.id))!.invite_code;
      const removed = (await as(ME, () => pg.query<Mine>('select * from public.remove_client($1)', [kit.id]))).rows[0]!;
      expect(removed.invite_code).not.toBe(code);
      expect((await join(OTHER, code)).rows).toEqual([]);
      const old = stay;
      expect(await depart(OTHER, op, 'leave', kit.id, old)).toBe(false);
      await rejoin();
      expect(await depart(OTHER, op, 'leave', kit.id, old)).toBe(false);
      expect((await mine(OTHER, kit.id))!.membership).toBe(stay);
    });

    it.each([
      ['they left', 'delete from public.space_members m where m.space_id = p_space and m.user_id = auth.uid();'],
      ['their role changed', "update public.space_members m set role = 'trainer' where m.space_id = p_space and m.user_id = auth.uid();"],
    ])('refuses a push if %s while it waited for its turn', async (_what, change) => {
      // One connection can't wait for itself, so the change happens inside the push, as it gets the lock.
      const lock = 'perform pg_advisory_xact_lock(hashtextextended(p_space::text, 0));';
      const { def } = (await pg.query<{ def: string }>(`select pg_get_functiondef('public.push_records(uuid, jsonb)'::regprocedure) def`)).rows[0]!;
      expect(def.split(lock)).toHaveLength(2);
      const send = (id: string) => as(OTHER, () => push(kit.id, [rec('setLogs', id, 1, 100)]));
      await send('before');
      await pg.exec(def.replace(lock, () => `${lock} ${change}`));
      try {
        await expect(send('after')).rejects.toThrow(/not a member of this space/);
      } finally {
        await pg.exec(def);
      }
      expect((await pg.query('select id from public.records where space_id = $1', [kit.id])).rows).toEqual([{ id: 'before' }]);
    });

    it('is not for signed-out callers, and forgets an account with the account', async () => {
      await pg.exec('set role anon');
      await expect(pg.query('select * from public.depart_space($1, $2, $3, $4)', [randomUUID(), 'leave', kit.id, stay])).rejects.toThrow(/permission denied/);
      await pg.exec('reset role');
      const user = randomUUID();
      await pg.query(`insert into auth.users values ($1, 'gone@example.test')`, [user]);
      await pg.query('insert into public.departures (user_id, operation, action, space_id, membership) values ($1, $2, $3, $4, $5)', [user, randomUUID(), 'leave', kit.id, stay]);
      await as(user, () => pg.query('select public.delete_account()'));
      expect((await pg.query('select 1 from public.departures where user_id = $1', [user])).rows).toEqual([]);
    });
  });

  it('caps a trainer at 50 client spaces', async () => {
    const n = Number((await pg.query<{ n: string }>(`select count(*) n from public.spaces where created_by = $1 and not personal`, [ME])).rows[0]!.n);
    for (let i = n; i < 50; i++) await as(ME, () => pg.query(`select * from public.create_space('c${i}')`));
    await expect(as(ME, () => pg.query(`select * from public.create_space('one more')`))).rejects.toThrow(/50 clients/);
    await pg.query(`delete from public.spaces where name like 'c%' and created_by = $1`, [ME]);
  });

  it("deletes an account: its spaces go, and its records in a trainer's space become deletion markers", async () => {
    const before = Math.max(0, ...(await as(ME, () => pull(space, 0))).map((r) => Number(r.rev)));
    await as(HER, () => push(space, [rec('setLogs', 'herlog', 1, 600, { programId: 'p1', exerciseId: 'squat', setPlanId: 'sp', week: 1, actualWeight: 135 })]));
    await as(HER, () => pg.query(`select * from public.create_space('hers', true)`));
    await as(HER, () => pg.query('select public.delete_account()'));
    expect((await pg.query('select 1 from auth.users where id = $1', [HER])).rows).toEqual([]);
    expect((await pg.query('select 1 from public.spaces where created_by = $1', [HER])).rows).toEqual([]);
    const changed = await as(ME, () => pull(space, before));
    const log = changed.find((r) => r.id === 'herlog')!;
    expect(log.data).toMatchObject({ id: 'herlog', programId: 'p1', setPlanId: 'sp' });
    expect(log.data.deletedAt).toBeGreaterThan(0);
    expect(log.data).not.toHaveProperty('actualWeight');
    // The trainer's records stay.
    expect((await as(ME, () => pull(space, 0))).some((r) => r.id === 'p1')).toBe(true);
  });
});

/** What the delete screen and the privacy policy promise (web's Sync.tsx, the iPhone's AccountDeletionView.swift). */
describe('deleting an account', () => {
  const COACH = '00000000-0000-0000-0000-0000000000d1';
  const ANA = '00000000-0000-0000-0000-0000000000d2';
  const FINDER = '00000000-0000-0000-0000-0000000000d3';
  const deleted = (id: string | null) =>
    pg.transaction(async (tx) => {
      await tx.exec('set local role anon');
      return (await tx.query<{ gone: boolean }>('select public.account_deleted($1) as gone', [id])).rows[0]!.gone;
    });
  let hers = '';
  let code = '';

  beforeAll(async () => {
    await pg.exec(`insert into auth.users values ('${COACH}', 'dcoach@example.test'), ('${ANA}', 'ana@example.test'), ('${FINDER}', null)`);
    await as(COACH, () => pg.query(`select public.set_account_type('trainer')`));
    const made = await as(COACH, () => pg.query<{ id: string; invite_code: string }>(`select * from public.create_space('ana')`));
    hers = made.rows[0]!.id;
    code = made.rows[0]!.invite_code;
    await join(ANA, code);
  });

  it("erases what a client wrote over a trainer's records, keeps the program, and retires the invite code", async () => {
    await as(COACH, () =>
      push(hers, [
        rec('programs', 'plan', 1, 100, { name: 'coach plan', weeks: 4 }),
        rec('exercises', 'row', 1, 100, { programId: 'plan', name: 'row' }),
        rec('setPlans', 'goal', 1, 100, { programId: 'plan', exerciseId: 'row', targetWeight: 40 }),
        // The trainer logged these first, in person. The client then corrected one.
        rec('setLogs', 'corrected', 1, 100, { programId: 'plan', actualWeight: 40 }),
        rec('setLogs', 'coachs', 1, 100, { programId: 'plan', actualWeight: 50 }),
      ]),
    );
    await as(ANA, () =>
      push(hers, [
        rec('setLogs', 'corrected', 2, 200, { programId: 'plan', actualWeight: 45 }),
        rec('setLogs', 'own', 2, 200, { programId: 'plan', actualWeight: 47 }),
        rec('exerciseNotes', 'note', 2, 200, { programId: 'plan', text: 'knee hurts' }),
        rec('setPlans', 'goal', 2, 200, { programId: 'plan', exerciseId: 'row', targetWeight: 45 }),
      ]),
    );
    // From before the server recorded who created a record.
    await pg.query(`update public.records set created_by = null where space_id = $1 and id = 'own'`, [hers]);
    expect(await deleted(ANA)).toBe(false);
    await as(ANA, () => pg.query('select public.delete_account()'));

    const rows = Object.fromEntries((await as(COACH, () => pull(hers, 0))).map((r) => [r.id, r.data as Record<string, unknown>]));
    for (const id of ['corrected', 'own', 'note']) {
      expect(rows[id]!.deletedAt).toBeGreaterThan(0);
      expect(rows[id]).not.toHaveProperty('actualWeight');
      expect(rows[id]).not.toHaveProperty('text');
    }
    expect(rows.coachs).toMatchObject({ actualWeight: 50 });
    expect(rows.plan).toMatchObject({ name: 'coach plan' });
    expect(rows.goal).toMatchObject({ targetWeight: 45 });
    // No row still names the account.
    expect((await pg.query('select id from public.records where created_by = $1 or pushed_by = $1', [ANA])).rows).toEqual([]);
    expect((await pg.query('select 1 from public.space_members where user_id = $1', [ANA])).rows).toEqual([]);
    expect((await join(FINDER, code)).rows).toEqual([]);
  });

  it('can be asked again after a lost reply, and nothing sent afterwards lands', async () => {
    // The access token outlives the login for up to an hour.
    await as(ANA, () => pg.query('select public.delete_account()'));
    await expect(as(ANA, () => push(hers, [rec('setLogs', 'late', 3, 300, { programId: 'plan' })]))).rejects.toThrow(/not a member/);
    await expect(as(ANA, () => pg.query(`select * from public.create_space('mine', true)`))).rejects.toThrow(/foreign key/);
    expect((await as(COACH, () => pull(hers, 0))).some((r) => r.id === 'late')).toBe(false);
  });

  it('tells a phone without a sign-in only whether an account is gone', async () => {
    expect(await deleted(ANA)).toBe(true);
    expect(await deleted(COACH)).toBe(false);
    expect(await deleted(null)).toBe(false);
    expect((await as(COACH, () => pg.query<{ gone: boolean }>('select public.account_deleted($1) as gone', [COACH]))).rows[0]!.gone).toBe(false);
  });

  it("deletes a trainer's client spaces with everything in them", async () => {
    await as(COACH, () => pg.query('select public.delete_account()'));
    expect((await pg.query('select 1 from public.spaces where id = $1', [hers])).rows).toEqual([]);
    expect((await pg.query('select 1 from public.records where space_id = $1', [hers])).rows).toEqual([]);
  });
});

describe('shared exercise library', () => {
  const A = '00000000-0000-0000-0000-0000000000a1';
  const B = '00000000-0000-0000-0000-0000000000b2';
  const ADMIN = '00000000-0000-0000-0000-0000000000ad';
  type Entry = { id: string; name: string; metric: string; muscles: string[]; equipment: string[]; status: string; mine: boolean };
  const submit = (user: string, name: string, metric = 'weight_reps', muscles: string[] = [], equipment: string[] = []) =>
    as(user, () => pg.query<Entry>('select * from public.library_submit($1, $2, $3, $4)', [name, metric, muscles, equipment])).then((r) => r.rows[0]!);
  const list = (user: string) => as(user, () => pg.query<Entry>('select * from public.library_list()')).then((r) => r.rows);
  const review = (user: string, id: string, approve: boolean, name: string | null = null) =>
    as(user, () => pg.query('select public.library_review($1, $2, $3)', [id, approve, name]));

  beforeAll(async () => {
    await pg.exec(`insert into auth.users values ('${A}', null), ('${B}', null), ('${ADMIN}', null)`);
    await pg.exec(`insert into public.library_admins values ('${ADMIN}')`);
  });

  it('keeps a suggestion to its author until an admin approves it', async () => {
    const mine = await submit(A, '  Cossack   Squat ', 'weight_reps', ['quads', 'adductors', 'quads'], ['dumbbell']);
    expect(mine).toMatchObject({ name: 'Cossack Squat', status: 'pending', mine: true, muscles: ['quads', 'adductors'] }); // as given, main one first
    // The same name again (any case) is the same suggestion.
    expect((await submit(A, 'cossack squat')).id).toBe(mine.id);
    expect((await list(A)).map((e) => e.name)).toContain('Cossack Squat');
    expect((await list(B)).map((e) => e.name)).not.toContain('Cossack Squat');
    const theirs = await submit(B, 'COSSACK SQUAT');
    expect(theirs.id).not.toBe(mine.id);

    // Only admins see the queue or review, and the queue says how many asked, not who.
    await expect(as(A, () => pg.query('select * from public.library_pending()'))).rejects.toThrow(/only library admins/);
    await expect(review(A, mine.id, true)).rejects.toThrow(/only library admins/);
    const queue = (await as(ADMIN, () => pg.query<{ id: string; name: string; suggested_by: string }>('select * from public.library_pending()'))).rows;
    const row = queue.find((q) => q.name.toLowerCase() === 'cossack squat')!;
    expect(Number(row.suggested_by)).toBe(2);
    expect(Object.keys(row)).not.toContain('created_by');

    await review(ADMIN, row.id, true, 'cossack squat');
    const seen = (await list(B)).filter((e) => e.name === 'cossack squat');
    expect(seen).toEqual([expect.objectContaining({ status: 'approved', muscles: ['quads', 'adductors'] })]);
    // Suggesting an approved name hands back the approved entry.
    expect((await submit(B, 'Cossack squat')).status).toBe('approved');
  });

  it('lets an admin withdraw an approved exercise, by the id everyone has', async () => {
    const made = await submit(A, 'Withdrawn row', 'weight_reps', ['lats']);
    await review(ADMIN, made.id, true);
    const waiting = await submit(B, 'Withdrawn row again');
    const seen = (await list(B)).find((e) => e.name === 'Withdrawn row')!;
    expect(seen.id).toBe(made.id);
    await expect(review(B, seen.id, false)).rejects.toThrow(/only library admins/);
    await review(ADMIN, seen.id, false);
    // Gone for everyone, its author included. Nothing else is touched.
    for (const user of [A, B, ADMIN]) expect((await list(user)).map((e) => e.name)).not.toContain('Withdrawn row');
    expect((await list(B)).find((e) => e.id === waiting.id)?.status).toBe('pending');
    // The name can be suggested again, and waits for review.
    expect(await submit(B, 'withdrawn row')).toMatchObject({ status: 'pending', mine: true });
  });

  it('keeps how many muscles are main ones, through review', async () => {
    const send = (name: string, muscles: string[], mains: number | null) =>
      as(A, () => pg.query<Entry & { mains: number }>('select * from public.library_submit($1, $2, $3, $4, $5)', [name, 'weight_reps', muscles, [], mains])).then((r) => r.rows[0]!);
    const press = await send('sled press', ['quads', 'quads', 'glutes', 'abs'], 3); // the repeat counts once
    expect(press).toMatchObject({ muscles: ['quads', 'glutes', 'abs'], mains: 2 });
    expect((await submit(A, 'older app', 'weight_reps', ['quads', 'glutes'])) as Entry & { mains: number }).toMatchObject({ mains: 1 });
    expect(await send('too many', ['quads'], 9)).toMatchObject({ mains: 1 });
    expect(await send('none', [], 0)).toMatchObject({ mains: 1 });

    // Approved as it is, then corrected.
    const now = async () => (await list(B)).find((e) => e.name === 'sled press');
    const pending = (await as(ADMIN, () => pg.query<{ name: string; mains: number }>('select * from public.library_pending()'))).rows;
    expect(pending.find((e) => e.name === 'sled press')).toMatchObject({ mains: 2 });
    // An older app sends the muscles back as they were, and knows nothing of main ones.
    await as(ADMIN, () => pg.query('select public.library_review($1, true, p_muscles => $2)', [press.id, press.muscles]));
    expect(await now()).toMatchObject({ muscles: ['quads', 'glutes', 'abs'], mains: 2 });
    await as(ADMIN, () => pg.query('select public.library_review($1, true, p_muscles => $2, p_mains => 1)', [press.id, ['glutes', 'quads']]));
    expect(await now()).toMatchObject({ muscles: ['glutes', 'quads'], mains: 1 });
  });

  it('accepts only the fixed muscle and equipment lists and sane names', async () => {
    await expect(submit(A, 'x')).rejects.toThrow(/2-60/);
    await expect(submit(A, '<script>alert(1)</script>')).rejects.toThrow(/2-60/);
    await expect(submit(A, 'a'.repeat(61))).rejects.toThrow(/2-60/);
    await expect(submit(A, 'fine name', 'sideways')).rejects.toThrow(/unknown metric/);
    await expect(submit(A, 'fine name', 'time', ['spleen'])).rejects.toThrow(/unknown muscle/);
    await expect(submit(A, 'fine name', 'time', [], ['trampoline'])).rejects.toThrow(/unknown equipment/);
  });

  it('validates, stores, updates, edits and drops shared how-tos', async () => {
    const submitHowTo = (user: string, name: string, howto: unknown) =>
      as(user, () =>
        pg.query<Entry & { howto: unknown }>('select * from public.library_submit($1, $2, $3, $4, $5, $6)', [
          name,
          'weight_reps',
          ['front delts'],
          ['barbell'],
          1,
          howto === null ? null : JSON.stringify(howto),
        ]),
      ).then((r) => r.rows[0]!);

    // Rejects links, control chars, unknown keys, too many lines, over-length lines, and > 1,200 total.
    await expect(submitHowTo(A, 'bad link lift', { steps: ['watch https://example.com'] })).rejects.toThrow(/links/);
    await expect(submitHowTo(A, 'bad www lift', { cues: ['check www.example.com'] })).rejects.toThrow(/links/);
    await expect(submitHowTo(A, 'bad ctrl lift', { steps: ['line one\nline two'] })).rejects.toThrow(/plain text/);
    await expect(submitHowTo(A, 'bad key lift', { extra: ['nope'] })).rejects.toThrow(/unknown how-to/);
    await expect(submitHowTo(A, 'too many cues', { cues: ['1', '2', '3', '4', '5'] })).rejects.toThrow(/invalid how-to/);
    await expect(submitHowTo(A, 'too long line', { steps: ['a'.repeat(121)] })).rejects.toThrow(/1-120/);
    const l120 = 'a'.repeat(120);
    await expect(
      submitHowTo(A, 'too long total', { setup: [l120, l120, l120], steps: [l120, l120, l120, l120, l120], cues: [l120, l120], mistakes: ['x'] }),
    ).rejects.toThrow(/too long/);

    // Submits cleaned how-to; author sees it in library_list, others do not until approved.
    const raw = { setup: ['  stand staggered  '], steps: ['  press up  ', '  lower slowly  '], cues: ['  brace ribs  '] };
    const created = await submitHowTo(A, 'landmine jammer', raw);
    expect(created.howto).toEqual({ setup: ['stand staggered'], steps: ['press up', 'lower slowly'], cues: ['brace ribs'], mistakes: [] });
    expect((await list(A)).find((e) => e.name === 'landmine jammer')).toMatchObject({ howto: created.howto });
    expect((await list(B)).find((e) => e.name === 'landmine jammer')).toBeUndefined();

    // Re-submitting the same pending entry by the same person updates its how-to.
    const updated = await submitHowTo(A, 'landmine jammer', { steps: ['press forward and up'], cues: ['keep ribs down'] });
    expect(updated.id).toBe(created.id);
    expect(updated.howto).toEqual({ setup: [], steps: ['press forward and up'], cues: ['keep ribs down'], mistakes: [] });

    // Pending queue returns the how-to; non-admin still cannot review.
    const pending = (await as(ADMIN, () => pg.query<{ id: string; name: string; howto: unknown }>('select * from public.library_pending()'))).rows;
    expect(pending.find((r) => r.id === created.id)?.howto).toEqual(updated.howto);
    await expect(
      as(A, () => pg.query('select public.library_review($1, true, p_howto => $2)', [created.id, JSON.stringify({ cues: ['hack'] })])),
    ).rejects.toThrow(/only library admins/);

    // Admin edits the how-to on approve; everyone sees the edited version.
    const edited = { setup: ['wedge barbell into corner'], steps: ['press up and forward'], cues: ['ribs stacked over pelvis'], mistakes: ['leaning back'] };
    await as(ADMIN, () => pg.query('select public.library_review($1, true, p_howto => $2)', [created.id, JSON.stringify(edited)]));
    expect((await list(B)).find((e) => e.name === 'landmine jammer')).toMatchObject({ status: 'approved', howto: edited });

    // Admin can drop the how-to cleanly without rejecting the entry.
    await as(ADMIN, () => pg.query('select public.library_review($1, true, p_drop_howto => true)', [created.id]));
    expect((await list(B)).find((e) => e.name === 'landmine jammer')).toMatchObject({ status: 'approved', howto: null });

    // Empty how-to normalizes to null.
    const emptyHowTo = await submitHowTo(A, 'empty howto lift', { setup: [], steps: [], cues: [], mistakes: [] });
    expect(emptyHowTo.howto).toBeNull();
  });

  it('limits suggestions to 20 a day', async () => {
    const n = Number((await pg.query<{ n: string }>(`select count(*) n from public.library_exercises where created_by = $1`, [A])).rows[0]!.n);
    for (let i = n; i < 20; i++) await submit(A, `move ${i}`);
    await expect(submit(A, 'one too many')).rejects.toThrow(/try again tomorrow/);
  });

  it('nobody reads or writes the tables directly', async () => {
    await expect(as(A, () => pg.query('select * from public.library_exercises'))).rejects.toThrow(/permission denied/);
    await expect(as(A, () => pg.query(`insert into public.library_admins values ('${A}')`))).rejects.toThrow(/permission denied/);
    expect((await as(A, () => pg.query<{ v: boolean }>('select public.library_is_admin() v'))).rows[0]!.v).toBe(false);
    expect((await as(ADMIN, () => pg.query<{ v: boolean }>('select public.library_is_admin() v'))).rows[0]!.v).toBe(true);
  });

  it('rejecting hides a suggestion, and deleting an account removes its unapproved ones but keeps approved ones', async () => {
    const odd = await submit(B, 'odd thing');
    await review(ADMIN, odd.id, false);
    expect((await list(B)).map((e) => e.name)).not.toContain('odd thing');
    const waiting = await submit(B, 'still waiting');
    await as(B, () => pg.query('select public.delete_account()'));
    expect((await pg.query('select 1 from public.library_exercises where id = $1', [waiting.id])).rows).toEqual([]);
    const approved = (await list(A)).find((e) => e.name === 'cossack squat');
    expect(approved).toBeDefined();
    expect((await pg.query<{ created_by: string | null }>('select created_by from public.library_exercises where created_by = $1', [B])).rows).toEqual([]);
  });
});

describe('personal records', () => {
  const TRAINER = '00000000-0000-0000-0000-0000000000c1';
  const CLIENT = '00000000-0000-0000-0000-0000000000c2';
  const NOSY = '00000000-0000-0000-0000-0000000000c3';
  let clientSpace = '';
  const pushMine = (user: string, rows: Row[]) =>
    as(user, () =>
      pg
        .query<{ id: string; data: { v: number } }>('select * from public.push_account_records($1::jsonb)', [JSON.stringify(rows)])
        .then((r) => Object.fromEntries(r.rows.map((x) => [x.id, x.data.v]))),
    );
  const mine = (user: string) => as(user, () => pg.query<{ id: string; data: { v: number } }>('select id, data from public.account_records order by id').then((r) => r.rows));
  const shared = (user: string) => as(user, () => pg.query<{ id: string }>('select * from public.shared_body_entries($1)', [clientSpace]).then((r) => r.rows.map((x) => x.id)));

  beforeAll(async () => {
    await pg.exec(`insert into auth.users values ('${TRAINER}', 'coach@example.test'), ('${CLIENT}', 'cara@example.test'), ('${NOSY}', null)`);
    await as(TRAINER, () => pg.query(`select public.set_account_type('trainer')`));
    const s = await as(TRAINER, () => pg.query<{ id: string; invite_code: string }>(`select * from public.create_space('cara')`));
    clientSpace = s.rows[0]!.id;
    await join(CLIENT, s.rows[0]!.invite_code);
  });

  it("keeps each account's body weight and settings to itself, last write wins", async () => {
    expect(await pushMine(CLIENT, [rec('bodyEntries', 'w-2026-12-01', 1, 10, { weight: 150 }), rec('accountSettings', 'settings', 1, 10, { unit: 'kg' }), rec('timers', 't1', 1, 10)])).toEqual({});
    expect(await pushMine(CLIENT, [rec('timers', 't1', 2, 20)])).toEqual({});
    expect(await pushMine(CLIENT, [rec('bodyEntries', 'w-2026-12-01', 0, 5)])).toEqual({ 'w-2026-12-01': 1 });
    expect((await mine(CLIENT)).map((r) => r.id)).toEqual(['settings', 't1', 'w-2026-12-01']);
    expect(await mine(TRAINER)).toEqual([]);
    expect(await mine(NOSY)).toEqual([]);
    // Nothing else gets in.
    await expect(pushMine(CLIENT, [rec('programs', 'p', 1, 1)])).rejects.toThrow(/invalid record/);
    // An oversized one is refused on its own; one dated ahead takes the server's time.
    const back = await as(CLIENT, () =>
      pg
        .query<{ id: string; data: { updatedAt: number }; updated_at: string; refused: string | null }>('select * from public.push_account_records($1::jsonb)', [
          JSON.stringify([rec('bodyEntries', 'big', 1, 1, { junk: 'x'.repeat(10_001) }), rec('bodyEntries', 'later', 1, nowMs() + 7_200_000)]),
        ])
        .then((r) => r.rows),
    );
    expect(back.find((r) => r.id === 'big')?.refused).toBe('too large');
    const later = back.find((r) => r.id === 'later')!;
    expect(later.refused).toBeNull();
    expect(Number(later.updated_at)).toBeLessThanOrEqual(nowMs());
    expect(later.data.updatedAt).toBe(Number(later.updated_at));
    expect((await mine(CLIENT)).map((r) => r.id)).not.toContain('big');
    await expect(as(CLIENT, () => pg.query(`insert into public.account_records values ('${CLIENT}', 'bodyEntries', 'x', '{}', 1, 1)`))).rejects.toThrow();
  });

  it('shares body weight with the trainer only while the client wants to and is their client', async () => {
    expect(await shared(TRAINER)).toEqual([]);
    await expect(as(TRAINER, () => pg.query('select public.set_body_share($1, true)', [clientSpace]))).rejects.toThrow(/only a client/);
    await as(CLIENT, () => pg.query('select public.set_body_share($1, true)', [clientSpace]));
    expect(await shared(TRAINER)).toEqual(['later', 'w-2026-12-01']);
    expect((await as(CLIENT, () => pg.query<{ s: string }>('select s from public.my_body_shares() s'))).rows.map((r) => r.s)).toEqual([clientSpace]);
    await expect(shared(NOSY)).rejects.toThrow(/only the trainer/);
    await expect(shared(CLIENT)).rejects.toThrow(/only the trainer/);
    // Turned off, then on again and the client leaves: either way it stops.
    await as(CLIENT, () => pg.query('select public.set_body_share($1, false)', [clientSpace]));
    expect(await shared(TRAINER)).toEqual([]);
    await as(CLIENT, () => pg.query('select public.set_body_share($1, true)', [clientSpace]));
    await as(CLIENT, () => pg.query('select public.leave_space($1)', [clientSpace]));
    expect(await shared(TRAINER)).toEqual([]);
    expect((await pg.query('select * from public.body_shares where user_id = $1', [CLIENT])).rows).toEqual([]);
  });

  it("shares check-ins separately from body weight, with only that client's trainer, and the client keeps them", async () => {
    const OTHER_TRAINER = '00000000-0000-0000-0000-0000000000c4';
    const DAN = '00000000-0000-0000-0000-0000000000c5';
    await pg.exec(`insert into auth.users values ('${OTHER_TRAINER}', null), ('${DAN}', null)`);
    await as(OTHER_TRAINER, () => pg.query(`select public.set_account_type('trainer')`));
    // Cara is back with her trainer; Dan trains with another one.
    const again = await as(TRAINER, () => pg.query<{ invite_code: string }>('select * from public.new_invite_code($1)', [clientSpace]));
    await join(CLIENT, again.rows[0]!.invite_code);
    const other = await as(OTHER_TRAINER, () => pg.query<{ id: string; invite_code: string }>(`select * from public.create_space('dan')`));
    await join(DAN, other.rows[0]!.invite_code);
    const checkIn = (week: string, v: number, extra: object = {}) => rec('checkIns', `checkin-${week}`, v, nowMs() - 1000, { weekStart: week, sleep: 4, ...extra });
    await pushMine(CLIENT, [checkIn('2026-11-22', 1), checkIn('2026-11-29', 2), checkIn('2026-12-06', 3), checkIn('2026-11-15', 4, { deletedAt: 5 })]);
    await pushMine(DAN, [checkIn('2026-12-06', 9)]);

    const overview = (user: string, since = '2026-11-29') =>
      as(user, () => pg.query<{ space_id: string; id: string }>('select * from public.shared_check_ins($1)', [since]).then((r) => r.rows.map((x) => `${x.space_id === clientSpace ? 'cara' : x.space_id === other.rows[0]!.id ? 'dan' : '?'}:${x.id ?? 'none'}`)));
    const myShares = (user: string, fn: string) => as(user, () => pg.query<{ s: string }>(`select s from public.${fn}() s`).then((r) => r.rows.map((x) => x.s)));
    expect(await overview(TRAINER)).toEqual([]); // not shared yet
    await expect(as(TRAINER, () => pg.query('select public.set_check_in_share($1, true)', [clientSpace]))).rejects.toThrow(/only a client/);
    await expect(as(CLIENT, () => pg.query('select public.set_share($1, $2, true)', [clientSpace, 'check_ins']))).rejects.toThrow(/permission denied/);

    // Check-ins on, body weight off: the trainer sees check-ins (newest first, from p_since, no deleted ones), not weight.
    await as(CLIENT, () => pg.query('select public.set_check_in_share($1, true)', [clientSpace]));
    expect(await overview(TRAINER)).toEqual(['cara:checkin-2026-12-06', 'cara:checkin-2026-11-29']);
    expect(await overview(TRAINER, '2026-01-01')).toEqual(['cara:checkin-2026-12-06', 'cara:checkin-2026-11-29', 'cara:checkin-2026-11-22']);
    // Shared, but nothing that recent: one row saying so.
    expect(await overview(TRAINER, '2027-01-01')).toEqual(['cara:none']);
    expect(await shared(TRAINER)).toEqual([]);
    expect(await myShares(CLIENT, 'my_check_in_shares')).toEqual([clientSpace]);
    expect(await myShares(CLIENT, 'my_body_shares')).toEqual([]);
    // Nobody else sees them: another trainer, the client herself, a stranger. Dan doesn't share.
    expect(await overview(OTHER_TRAINER)).toEqual([]);
    expect(await overview(CLIENT)).toEqual([]);
    expect(await overview(NOSY)).toEqual([]);
    await as(DAN, () => pg.query('select public.set_check_in_share($1, true)', [other.rows[0]!.id]));
    expect(await overview(OTHER_TRAINER)).toEqual(['dan:checkin-2026-12-06']);
    expect(await overview(TRAINER)).toEqual(['cara:checkin-2026-12-06', 'cara:checkin-2026-11-29']);

    // Body weight on as well (as an older app would, through set_body_share), then off again: check-ins stay shared.
    await as(CLIENT, () => pg.query('select public.set_body_share($1, true)', [clientSpace]));
    expect((await shared(TRAINER)).length).toBeGreaterThan(0);
    await as(CLIENT, () => pg.query('select public.set_body_share($1, false)', [clientSpace]));
    expect(await shared(TRAINER)).toEqual([]);
    expect((await overview(TRAINER)).length).toBe(2);
    // Check-ins off too: the row goes.
    await as(CLIENT, () => pg.query('select public.set_check_in_share($1, false)', [clientSpace]));
    expect(await overview(TRAINER)).toEqual([]);
    expect((await pg.query('select * from public.body_shares where user_id = $1', [CLIENT])).rows).toEqual([]);

    // Shared again, then the trainer removes her: access ends, her check-ins stay hers.
    await as(CLIENT, () => pg.query('select public.set_check_in_share($1, true)', [clientSpace]));
    expect((await overview(TRAINER)).length).toBe(2);
    await as(TRAINER, () => pg.query('select * from public.remove_client($1)', [clientSpace]));
    expect(await overview(TRAINER)).toEqual([]);
    expect((await mine(CLIENT)).filter((r) => r.id.startsWith('checkin-')).length).toBe(4);
    // Dan leaves his: the same.
    await as(DAN, () => pg.query('select public.leave_space($1)', [other.rows[0]!.id]));
    expect(await overview(OTHER_TRAINER)).toEqual([]);
    expect((await mine(DAN)).map((r) => r.id)).toEqual(['checkin-2026-12-06']);
  });

  it('turns an existing body weight share into a weight-only one', async () => {
    // A row from before the flags (only user and space) means body weight, never check-ins.
    const LEGACY = '00000000-0000-0000-0000-0000000000c6';
    await pg.exec(`insert into auth.users values ('${LEGACY}', null)`);
    const code = (await as(TRAINER, () => pg.query<{ invite_code: string }>('select * from public.new_invite_code($1)', [clientSpace]))).rows[0]!.invite_code;
    await join(LEGACY, code);
    await pg.query('insert into public.body_shares (user_id, space_id) values ($1, $2)', [LEGACY, clientSpace]);
    expect((await pg.query<{ weight: boolean; check_ins: boolean }>('select weight, check_ins from public.body_shares where user_id = $1', [LEGACY])).rows).toEqual([{ weight: true, check_ins: false }]);
    await as(LEGACY, () => pg.query('select public.leave_space($1)', [clientSpace]));
  });

  it('goes with the account', async () => {
    await as(CLIENT, () => pg.query('select public.delete_account()'));
    expect((await pg.query('select * from public.account_records where user_id = $1', [CLIENT])).rows).toEqual([]);
  });
});

/*
 * A set plan holds two things that change on their own: the goals the app works out, and the goal
 * someone set by hand (override, with the time it was set or cleared in overrideAt). See docs/adr/0012.
 */
describe('goals set by hand', () => {
  const COACH = '00000000-0000-0000-0000-0000000000d1';
  const LIFTER = '00000000-0000-0000-0000-0000000000d2';
  type Plan = { id: string; updatedAt: number } & Record<string, unknown>;
  let spaceId = '';
  let n = 0;
  /** A set plan of its own for each test. */
  const slot = () => ({ ...goalMerge.plan, id: `squat:w4:s${++n}`, setNumber: n });
  const pushPlans = (user: string, ...plans: Plan[]) =>
    as(user, () => pushAll(spaceId, plans.map((p) => ({ kind: 'setPlans', id: p.id, data: p, updated_at: p.updatedAt }))));
  const stored = async (id: string) =>
    (await pg.query<{ data: Plan; updated_at: string; rev: string }>(`select data, updated_at, rev from public.records where space_id = $1 and kind = 'setPlans' and id = $2`, [spaceId, id])).rows[0]!;
  const goal = (weight: number, at?: number) => ({ override: { weight, reps: 5, propagate: false }, ...(at === undefined ? {} : { overrideAt: at }) });

  beforeAll(async () => {
    await pg.exec(`insert into auth.users values ('${COACH}', 'goals@example.test'), ('${LIFTER}', 'lifter@example.test')`);
    await as(COACH, () => pg.query(`select public.set_account_type('trainer')`));
    const s = await as(COACH, () => pg.query<{ id: string; invite_code: string }>(`select * from public.create_space('goals')`));
    spaceId = s.rows[0]!.id;
    await join(LIFTER, s.rows[0]!.invite_code);
  });

  describe.each(goalMerge.cases.map((c) => [c.name, c] as const))('%s', (_name, { versions, merged }) => {
    it.each([
      ['in that order', [0, 1]],
      ['the other way round', [1, 0]],
    ] as const)('%s', async (_, order) => {
      const plan = slot();
      const want = { ...plan, ...merged } as Plan;
      let back: Returned[] = [];
      const sent = order.map((i) => ({ ...plan, ...versions[i] }) as Plan);
      for (const p of sent) back = await pushPlans(COACH, p);
      const row = await stored(plan.id);
      expect(row.data).toEqual(want);
      expect(Number(row.updated_at)).toBe(want.updatedAt);
      // The phone that pushed last is told what was stored, unless that's what it sent.
      if (JSON.stringify(sent[1]) === JSON.stringify({ ...plan, ...merged })) expect(back).toEqual([]);
      else expect(back).toEqual([expect.objectContaining({ id: plan.id, data: want, refused: null })]);

      // Sent again, as after a lost reply: nothing changes, so nothing goes out to other phones.
      for (const p of sent) await pushPlans(COACH, p);
      expect(await stored(plan.id)).toEqual(row);
    });
  });

  it('gives any two versions the same result as the app', async () => {
    let seed = 1;
    const pick = (n: number) => (seed = (seed * 48271) % 2147483647) % n;
    // Few different times, so many pairs share a goal time or were planned at different ones.
    const version = (plan: object, updatedAt: number) =>
      ({
        ...plan, goalWeight: pick(9), createdAt: 100 + 300 * pick(3), updatedAt,
        ...(pick(5) < 3 ? { override: { weight: 60 + pick(2), reps: 5, propagate: pick(2) === 1 } } : {}),
        ...(pick(4) ? { overrideAt: 200 + 200 * pick(5) } : {}),
        ...(pick(12) ? {} : { deletedAt: updatedAt }),
      }) as SetPlan & Plan;
    // One time is even and the other odd, so there's always a newer row.
    const pairs = Array.from({ length: 400 }, () => {
      const plan = slot();
      return [version(plan, 200 + 2 * pick(500)), version(plan, 201 + 2 * pick(500))] as const;
    });
    await pushPlans(COACH, ...pairs.map(([first]) => first));
    await pushPlans(COACH, ...pairs.map(([, second]) => second));
    const { rows } = await pg.query<{ id: string; data: Plan }>(`select id, data from public.records where space_id = $1 and kind = 'setPlans'`, [spaceId]);
    const stored = new Map(rows.map((r) => [r.id, r.data]));
    const merged = pairs.map(([a, b]) => (a.updatedAt > b.updatedAt ? mergePlans(a, b) : mergePlans(b, a)));
    expect(merged.map((p) => stored.get(p.id))).toEqual(merged);
    expect(merged.filter((p, i) => !pairs[i]!.includes(p as SetPlan & Plan)).length).toBeGreaterThan(50);
  });

  it('merges a phone that logged offline with a goal its trainer set meanwhile, whoever syncs first', async () => {
    const plan = slot();
    await pushPlans(COACH, { ...plan, goalWeight: 45, updatedAt: 1000 });
    await pushPlans(COACH, { ...plan, goalWeight: 45, ...goal(80, 2000), updatedAt: 2000 });
    const [back] = await pushPlans(LIFTER, { ...plan, goalWeight: 50, updatedAt: 3000 });
    expect(back!.data).toMatchObject({ goalWeight: 50, ...goal(80, 2000), updatedAt: 3001 });
    // What the phone takes from that is the stored row, so it has nothing left to send.
    expect(await pushPlans(LIFTER, back!.data as Plan)).toEqual([]);
    // The lifter may set goals too, and the later choice wins whoever made it.
    expect(await pushPlans(LIFTER, { ...(back!.data as Plan), ...goal(85, 4000), updatedAt: 4000 })).toEqual([]);
    expect((await stored(plan.id)).data).toMatchObject({ goalWeight: 50, ...goal(85, 4000) });
  });

  it("a goal changed in an app from before goal times can't be undone by a phone that hasn't seen it", async () => {
    const plan = slot();
    await pushPlans(COACH, { ...plan, goalWeight: 45, ...goal(80, 2000), updatedAt: 2000 });
    // The old app sets 90 and keeps the 2000 it downloaded. The other phone still has 80, and works its goals out again.
    await pushPlans(LIFTER, { ...plan, goalWeight: 45, ...goal(90, 2000), updatedAt: 3000 });
    const [back] = await pushPlans(COACH, { ...plan, goalWeight: 50, ...goal(80, 2000), updatedAt: 5000 });
    expect(back!.data).toMatchObject({ goalWeight: 50, ...goal(90, 3000) });
  });

  it('gives a goal dated ahead the server time, and still takes one set after it', async () => {
    const plan = slot();
    const before = nowMs();
    const ahead = before + 7_200_000;
    const [back] = await pushPlans(COACH, { ...plan, ...goal(80, ahead), updatedAt: before });
    const at = back!.data as unknown as { overrideAt: number };
    expect(at.overrideAt).toBeGreaterThanOrEqual(before);
    expect(at.overrideAt).toBeLessThanOrEqual(nowMs());
    const later = nowMs() + 1000;
    expect(await pushPlans(COACH, { ...plan, ...goal(85, later), updatedAt: later })).toEqual([]);
    expect((await stored(plan.id)).data).toMatchObject(goal(85, later));
  });

  it('counts a goal as later than the one it replaced, even with both clocks ahead', async () => {
    const plan = slot();
    const halfHourAhead = nowMs() + 1_800_000;
    await pushPlans(COACH, { ...plan, ...goal(80, halfHourAhead), updatedAt: halfHourAhead });
    // This phone is two hours ahead. It has the 80, and its user picks 85 instead.
    const twoHoursAhead = nowMs() + 7_200_000;
    const [back] = await pushPlans(LIFTER, { ...plan, ...goal(85, twoHoursAhead), updatedAt: twoHoursAhead });
    expect(back!.data).toMatchObject(goal(85, halfHourAhead + 1));
    // The first phone still has 80 and hasn't seen the 85.
    const [first] = await pushPlans(COACH, { ...plan, goalWeight: 50, ...goal(80, halfHourAhead), updatedAt: halfHourAhead + 5000 });
    expect(first!.data).toMatchObject({ goalWeight: 50, ...goal(85, halfHourAhead + 1) });
  });

  it("treats a time that isn't a number as none", async () => {
    const plan = slot();
    await pushPlans(COACH, { ...plan, ...goal(80, 2000), updatedAt: 2000 });
    const [back] = await pushPlans(COACH, { ...plan, goalWeight: 50, ...goal(60), overrideAt: 'soon', updatedAt: 5000 });
    expect(back).toMatchObject({ refused: null, data: { goalWeight: 50, ...goal(80, 2000) } });
  });

  it('has a check for the SQL editor that says whether the database does this, and stores nothing', async () => {
    const check = readFileSync(new URL('../../supabase/checks/goal-times.sql', import.meta.url), 'utf8');
    const counts = async () => (await pg.query('select (select count(*) from public.spaces) as spaces, (select count(*) from public.space_members) as members, (select count(*) from public.records) as records')).rows;
    const before = await counts();
    await pg.exec(check);
    await forgetGoalTimes(pg);
    try {
      await expect(pg.exec(check)).rejects.toThrow(/does not keep goals set by hand yet/);
    } finally {
      await pg.exec(schemaSql());
    }
    await pg.exec(check);
    expect(await counts()).toEqual(before);
    // A project nobody has signed in to yet, with the same schema.
    const empty = await startServer();
    await expect(empty.exec(check)).rejects.toThrow(/Sign in to the app once, then run this again/);
    await empty.close();
  });

  it('leaves every other kind of record to its own time', async () => {
    const at = (updatedAt: number, overrideAt: number) => ({ kind: 'setLogs', id: 'log', data: { id: 'log', updatedAt, overrideAt, createdAt: 1 }, updated_at: updatedAt });
    await as(COACH, () => pushAll(spaceId, [at(2000, 9000)]));
    expect(await as(COACH, () => pushAll(spaceId, [at(3000, 1)]))).toEqual([]);
  });
});

/*
 * The server keeps its own list of record kinds (check constraints, and which kinds a client may
 * push to a trainer's space). These must match domain/kinds.ts: a kind missing on the server
 * would be refused on every push, one missing here would be dropped on every pull.
 */
describe('record kinds', () => {
  /** The quoted names in a piece of SQL, as a sorted list. */
  const names = (sql: string) => [...sql.matchAll(/'([A-Za-z]+)'/g)].map((m) => m[1]!).sort();
  const sorted = (kinds: readonly string[]) => [...kinds].sort();

  const constraint = async (name: string) =>
    (await pg.query<{ def: string }>('select pg_get_constraintdef(oid) as def from pg_constraint where conname = $1', [name])).rows[0]?.def ?? '';

  /** The list in `<lhs> not in (...)` inside a function's body. */
  const notInList = async (fn: string, lhs: string) => {
    const src = (await pg.query<{ src: string }>('select prosrc as src from pg_proc where proname = $1', [fn])).rows[0]?.src ?? '';
    const head = `${lhs} not in (`;
    const at = src.indexOf(head);
    expect(at, `${fn} checks ${lhs} against a list of kinds`).toBeGreaterThanOrEqual(0);
    return names(src.slice(at + head.length, src.indexOf(')', at)));
  };

  it('allows exactly the space record kinds in records', async () => {
    expect(names(await constraint('records_kind_check'))).toEqual(sorted(RECORD_KINDS));
  });

  it('allows exactly the account record kinds in account_records', async () => {
    expect(names(await constraint('account_records_kind_check'))).toEqual(sorted(ACCOUNT_KINDS));
    expect(await notInList('push_account_records', 'i.kind')).toEqual(sorted(ACCOUNT_KINDS));
  });

  it("refuses a trainer exactly the kinds that aren't theirs to write in a client's space", async () => {
    const src = (await pg.query<{ src: string }>("select prosrc as src from pg_proc where proname = 'push_records'")).rows[0]!.src;
    const refused = [...src.matchAll(/v_role = 'trainer' and not \(select s\.personal[^;]*i\.kind = '(\w+)'/g)].map((m) => m[1]!);
    expect(sorted(refused)).toEqual(sorted(TRAINER_UNWRITABLE));
  });

  it('lets a client push exactly the client-writable kinds', async () => {
    expect(await notInList('push_records', "e->>'kind'")).toEqual(sorted(CLIENT_WRITABLE));
  });
});

describe('the schema on Supabase', () => {
  // Supabase loads pg-safeupdate, which refuses an update or delete with no where (even on a temp
  // table, in a function), and PGlite can't load it. So check the text: `where true` for every row.
  it('gives every update and delete a where', () => {
    const sql = schemaSql().replace(/--[^\n]*/g, '');
    const statements = [...sql.matchAll(/(?<![\w.])(?<!do\s)(?:update|delete\s+from)\s+(?:only\s+)?[a-z_]+\.[a-z_]+/gi)].map((m) => sql.slice(m.index, sql.indexOf(';', m.index)));
    expect(statements.length).toBeGreaterThan(20);
    expect(statements.filter((s) => !/\bwhere\b/i.test(s)).map((s) => s.replace(/\s+/g, ' ').slice(0, 60))).toEqual([]);
  });
});

describe('passwords', () => {
  const PERSON = '00000000-0000-0000-0000-0000000000e1';
  const DEMO = '00000000-0000-0000-0000-0000000000e2';
  const password = async (id: string) =>
    (await pg.query<{ p: string | null }>('select encrypted_password as p from auth.users where id = $1', [id])).rows[0]!.p;
  const set = (id: string) => pg.query(`update auth.users set encrypted_password = 'hash' where id = $1`, [id]);

  it('stay only on listed accounts', async () => {
    await pg.exec(`insert into auth.users values ('${PERSON}', 'person@example.test', 'hash'), ('${DEMO}', 'demo@example.test', 'hash')`);
    expect([await password(PERSON), await password(DEMO)]).toEqual([null, null]);
    await pg.query('insert into public.password_accounts (user_id) values ($1)', [DEMO]);
    await Promise.all([set(PERSON), set(DEMO)]);
    expect([await password(PERSON), await password(DEMO)]).toEqual([null, 'hash']);
  });

  it('set before the rule existed are cleared by running the schema, except on listed accounts', async () => {
    await pg.exec('drop trigger clear_password on auth.users');
    await set(PERSON);
    expect(await password(PERSON)).toBe('hash');
    await pg.exec(schemaSql());
    expect([await password(PERSON), await password(DEMO)]).toEqual([null, 'hash']);
    await set(PERSON);
    expect(await password(PERSON)).toBeNull();
  });

  it('are listed by the project owner only', async () => {
    for (const sql of ['select * from public.password_accounts', `insert into public.password_accounts values ('${PERSON}')`]) {
      await expect(as(PERSON, () => pg.query(sql))).rejects.toThrow(/permission denied/);
      await expect(asUser(pg, undefined, (tx) => tx.query(sql))).rejects.toThrow(/permission denied/);
    }
  });

  it('do not keep a listed account from being deleted', async () => {
    await as(DEMO, () => pg.query('select public.delete_account()'));
    expect((await pg.query('select 1 from public.password_accounts where user_id = $1', [DEMO])).rows).toEqual([]);
  });
});
