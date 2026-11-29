import { PGlite } from '@electric-sql/pglite';
import { readFileSync } from 'node:fs';
import { beforeAll, describe, expect, it } from 'vitest';

/*
 * Runs supabase/schema.sql against a real Postgres (PGlite) with a minimal stand-in for
 * Supabase's auth schema and roles, then checks membership, RLS and last-write-wins.
 */

const SUPABASE_STUB = `
  create role anon nologin;
  create role authenticated nologin;
  grant usage on schema public to anon, authenticated;
  create schema auth;
  grant usage on schema auth to anon, authenticated;
  create table auth.users (id uuid primary key, email text);
  create function auth.uid() returns uuid language sql stable as
    $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
`;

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

/** Returns the ids that lost, with the stored winner's value. */
const push = (space: string, rows: { kind: string; id: string; data: object; updated_at: number }[]) =>
  pg
    .query<{ id: string; data: { v: number } }>('select * from public.push_records($1, $2::jsonb)', [space, JSON.stringify(rows)])
    .then((r) => Object.fromEntries(r.rows.map((x) => [x.id, x.data.v ?? null])));

const pull = (space: string, after: number) =>
  pg
    .query<{ id: string; data: { v: number }; rev: string }>('select id, data, rev from public.records where space_id = $1 and rev > $2 order by rev', [space, after])
    .then((r) => r.rows);

let space = '';

beforeAll(async () => {
  pg = new PGlite();
  await pg.exec(SUPABASE_STUB);
  await pg.exec(`insert into auth.users values ('${ME}', 'me@example.test'), ('${HER}', 'her@example.test'), ('${STRANGER}', null), ('${OTHER}', null)`);
  const sql = readFileSync(new URL('../../supabase/schema.sql', import.meta.url), 'utf8');
  await pg.exec(sql);
  await pg.exec(sql); // re-runnable
});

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

  it('makes the creator the trainer and lets one client join with the invite code', async () => {
    const s = await as(ME, () => pg.query<{ id: string; invite_code: string; role: string; trainer_email: string; personal: boolean }>(`select * from public.create_space('anna')`));
    const row = s.rows[0]!;
    space = row.id;
    expect(row).toMatchObject({ role: 'trainer', trainer_email: 'me@example.test', personal: false });
    expect(row.invite_code).toMatch(/^[0-9a-f]{8}$/);
    const joined = await as(HER, () => pg.query<{ role: string; invite_code: string | null; members: number }>('select * from public.join_space($1)', [row.invite_code.toUpperCase()]));
    expect(joined.rows[0]).toMatchObject({ role: 'client', invite_code: null, members: 2 });
    // Joining again (a second phone) is fine; a second client is not.
    await as(HER, () => pg.query('select * from public.join_space($1)', [row.invite_code]));
    await expect(as(STRANGER, () => pg.query('select * from public.join_space($1)', [row.invite_code]))).rejects.toThrow(/already been used/);
    await expect(as(STRANGER, () => pg.query(`select * from public.join_space('nope')`))).rejects.toThrow(/no trainer/);
    const mine = await as(HER, () => pg.query<{ id: string; role: string }>('select * from public.my_spaces()'));
    expect(mine.rows).toEqual([expect.objectContaining({ id: space, role: 'client' })]);
  });

  it('makes one personal space per account that nobody can join', async () => {
    const a = await as(ME, () => pg.query<{ id: string; invite_code: string }>(`select * from public.create_space('my programs', true)`));
    const b = await as(ME, () => pg.query<{ id: string }>(`select * from public.create_space('again', true)`));
    expect(b.rows[0]!.id).toBe(a.rows[0]!.id);
    await expect(as(OTHER, () => pg.query('select * from public.join_space($1)', [a.rows[0]!.invite_code]))).rejects.toThrow(/no trainer/);
    const mine = await as(ME, () => pg.query<{ name: string; personal: boolean }>('select * from public.my_spaces()'));
    expect(mine.rows.map((r) => [r.name, r.personal])).toEqual([
      ['my programs', true],
      ['anna', false],
    ]);
  });

  it('lets clients log sets and add exercises but not change programs', async () => {
    await expect(as(HER, () => push(space, [{ kind: 'programs', id: 'px', data: { v: 1 }, updated_at: 1 }]))).rejects.toThrow(/only the trainer/);
    await expect(as(HER, () => push(space, [{ kind: 'setLogs', id: 'l', data: { v: 1 }, updated_at: 1 }, { kind: 'days', id: 'd', data: {}, updated_at: 1 }]))).rejects.toThrow(/only the trainer/);
    expect(
      await as(HER, () =>
        push(space, [
          { kind: 'setLogs', id: 'l', data: { v: 1 }, updated_at: 1 },
          { kind: 'setPlans', id: 'sp', data: { v: 1 }, updated_at: 1 },
          { kind: 'workouts', id: 'w', data: { v: 1 }, updated_at: 1 },
          { kind: 'exercises', id: 'e', data: { v: 1 }, updated_at: 1 },
        ]),
      ),
    ).toEqual({});
  });

  it('keeps the newest write per record and pulls by revision', async () => {
    expect(await as(ME, () => push(space, [{ kind: 'programs', id: 'p1', data: { v: 1 }, updated_at: 100 }]))).toEqual({});
    // Older write loses; newer wins; duplicates in one push keep the newest.
    expect(await as(ME, () => push(space, [{ kind: 'programs', id: 'p1', data: { v: 0 }, updated_at: 50 }]))).toEqual({ p1: 1 });
    expect(
      await as(ME, () =>
        push(space, [
          { kind: 'programs', id: 'p1', data: { v: 2 }, updated_at: 200 },
          { kind: 'programs', id: 'p1', data: { v: 3 }, updated_at: 300 },
          { kind: 'days', id: 'd1', data: { v: 1 }, updated_at: 300 },
        ]),
      ),
    ).toEqual({});
    const rows = await as(ME, () => pull(space, 0));
    expect(Object.fromEntries(rows.filter((r) => ['p1', 'd1'].includes(r.id)).map((r) => [r.id, r.data.v]))).toEqual({ p1: 3, d1: 1 });
    const cursor = Math.max(...rows.map((r) => Number(r.rev)));
    expect(await as(ME, () => pull(space, cursor))).toEqual([]);
    // Re-pushing the same thing is a no-op and doesn't bump the revision.
    expect(await as(ME, () => push(space, [{ kind: 'days', id: 'd1', data: { v: 1 }, updated_at: 300 }]))).toEqual({});
    expect(await as(ME, () => pull(space, cursor))).toEqual([]);
  });

  it('breaks updatedAt ties the same way whichever order they arrive in', async () => {
    await as(ME, () => push(space, [{ kind: 'setLogs', id: 't', data: { v: 1 }, updated_at: 500 }]));
    const lost = await as(HER, () => push(space, [{ kind: 'setLogs', id: 't', data: { v: 2 }, updated_at: 500 }]));
    const a = (await as(ME, () => pull(space, 0))).find((r) => r.id === 't')!.data.v;
    // Whoever lost the tie is told the winner.
    if (a === 1) expect(lost).toEqual({ t: 1 });
    else expect(lost).toEqual({});
    const lost2 = await as(ME, () => push(space, [{ kind: 'setLogs', id: 't', data: { v: 1 }, updated_at: 500 }]));
    const b = (await as(ME, () => pull(space, 0))).find((r) => r.id === 't')!.data.v;
    expect(a).toBe(b);
    expect(lost2).toEqual(a === 1 ? {} : { t: 2 });
  });

  it('keeps strangers out', async () => {
    expect((await as(STRANGER, () => pull(space, 0))).length).toBe(0);
    expect((await as(STRANGER, () => pg.query('select * from public.spaces'))).rows).toEqual([]);
    await expect(as(STRANGER, () => push(space, [{ kind: 'days', id: 'x', data: {}, updated_at: 1 }]))).rejects.toThrow(/not a member/);
    // Direct writes are refused even for members.
    await expect(as(ME, () => pg.query(`insert into public.records values ($1, 'days', 'y', '{}', 1, 1, null)`, [space]))).rejects.toThrow(/permission denied/);
    await expect(as(ME, () => push(space, [{ kind: 'bogus', id: 'z', data: {}, updated_at: 1 }]))).rejects.toThrow(/check constraint/);
  });
});
