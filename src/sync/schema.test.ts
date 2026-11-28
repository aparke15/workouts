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
  create table auth.users (id uuid primary key);
  create function auth.uid() returns uuid language sql stable as
    $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
`;

const ME = '00000000-0000-0000-0000-000000000001';
const HER = '00000000-0000-0000-0000-000000000002';
const STRANGER = '00000000-0000-0000-0000-000000000003';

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
  await pg.exec(`insert into auth.users values ('${ME}'), ('${HER}'), ('${STRANGER}')`);
  const sql = readFileSync(new URL('../../supabase/schema.sql', import.meta.url), 'utf8');
  await pg.exec(sql);
  await pg.exec(sql); // re-runnable
});

describe('supabase schema', () => {
  it('creates a space and lets her join with the invite code', async () => {
    const s = await as(ME, () => pg.query<{ id: string; invite_code: string }>(`select * from public.create_space('ours')`));
    space = s.rows[0]!.id;
    const code = s.rows[0]!.invite_code;
    expect(code).toMatch(/^[0-9a-f]{8}$/);
    await as(HER, () => pg.query('select public.join_space($1)', [code.toUpperCase()]));
    const members = await as(HER, () => pg.query('select user_id from public.space_members where space_id = $1', [space]));
    expect(members.rows).toHaveLength(2);
    await expect(as(STRANGER, () => pg.query(`select public.join_space('nope')`))).rejects.toThrow(/no space/);
  });

  it('keeps the newest write per record and pulls by revision', async () => {
    expect(await as(ME, () => push(space, [{ kind: 'programs', id: 'p1', data: { v: 1 }, updated_at: 100 }]))).toEqual({});
    // Older write loses; newer wins; duplicates in one push keep the newest.
    expect(await as(HER, () => push(space, [{ kind: 'programs', id: 'p1', data: { v: 0 }, updated_at: 50 }]))).toEqual({ p1: 1 });
    expect(
      await as(HER, () =>
        push(space, [
          { kind: 'programs', id: 'p1', data: { v: 2 }, updated_at: 200 },
          { kind: 'programs', id: 'p1', data: { v: 3 }, updated_at: 300 },
          { kind: 'days', id: 'd1', data: { v: 1 }, updated_at: 300 },
        ]),
      ),
    ).toEqual({});
    const rows = await as(ME, () => pull(space, 0));
    expect(Object.fromEntries(rows.map((r) => [r.id, r.data.v]))).toEqual({ p1: 3, d1: 1 });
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
