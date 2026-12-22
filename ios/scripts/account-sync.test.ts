import { readFileSync, writeFileSync } from 'node:fs';
import { afterAll, beforeAll, expect, it } from 'vitest';
import { TestServer } from '../../src/sync/testRemote';
import { START_TIMEOUT_MS, asUser } from '../../src/sync/testServer';

/*
 * The PostgREST calls the native adapter makes (ios/WorkoutKit/Sources/WorkoutSync/LiveSync.swift),
 * run as synthetic identities against supabase/schema.sql in PGlite (ADR 0001). Each exchange
 * records the HTTP request the adapter must build, the reply PostgREST would send and, for
 * record calls, what the web adapter's toRemote makes of it (src/sync/supabase.ts). Swift
 * replays the file offline in SupabaseContractTests. No auth server, network or real account.
 *
 *   pnpm exec vitest run --dir ios ios/scripts/account-sync.test.ts                       check
 *   ACCOUNT_CASES=write pnpm exec vitest run --dir ios ios/scripts/account-sync.test.ts   regenerate
 */

const OUT = new URL('../WorkoutKit/Tests/WorkoutKitTests/AccountCases/supabase-contract.json', import.meta.url);

type Query = [string, string][];
interface Exchange {
  step: string;
  user: string;
  request: { method: 'GET' | 'POST'; path: string; query?: Query; body?: unknown };
  status: number;
  response: unknown;
  /** Records only: the web adapter's rows (Number revisions, NULL refusal revision as 0). */
  normalized?: unknown;
  /** The logical request the native Replicator hands the adapter. */
  logical?: unknown;
}

let server: TestServer;
const exchanges: Exchange[] = [];
const users = new Map<string, string>();

beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);
afterAll(async () => {
  await server?.pg.close();
});

const plain = (v: unknown): unknown => {
  if (typeof v === 'bigint') return Number(v);
  if (v instanceof Date) return v.toISOString();
  if (Array.isArray(v)) return v.map(plain);
  if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, plain(x)]));
  return v;
};

// The web adapter: rev and updated_at through Number, refused only when set.
const toRemote = (rows: Record<string, unknown>[]) =>
  rows.map((r) => ({ kind: r.kind, id: r.id, data: r.data, updated_at: Number(r.updated_at), rev: Number(r.rev), ...(r.refused ? { refused: r.refused } : {}) }));

async function call(step: string, user: string, request: Exchange['request'], sql: string, params: unknown[], extra: Partial<Exchange> = {}) {
  try {
    const result = await asUser(server.pg, users.get(user), (tx) => tx.query<Record<string, unknown>>(sql, params));
    const rows = plain(result.rows) as Record<string, unknown>[];
    exchanges.push({ step, user, request, status: 200, response: rows, ...extra });
    return rows;
  } catch (error) {
    const code = (error as { code?: string }).code ?? 'unknown';
    // PostgREST answers 42501 with 403 for a signed-in role and 22023/54000 with 400.
    const status = code === '42501' ? 403 : 400;
    exchanges.push({ step, user, request, status, response: { code }, ...extra });
    return undefined;
  }
}

const scalar = async (step: string, user: string, fn: string, body: Record<string, unknown>, sql: string, params: unknown[]) => {
  const result = await asUser(server.pg, users.get(user), (tx) => tx.query<{ v: unknown }>(sql, params));
  const value = plain(result.rows[0]?.v ?? null);
  exchanges.push({ step, user, request: { method: 'POST', path: `rest/v1/rpc/${fn}`, body }, status: 200, response: value });
  return value;
};

const pullQuery = (after: number, kinds: string[], space?: string): Query => [
  ['select', 'kind,id,data,updated_at,rev'],
  ...(space ? ([['space_id', `eq.${space}`]] as Query) : []),
  ['kind', `in.(${kinds.join(',')})`],
  ['rev', `gt.${after}`],
  ['order', 'rev.asc'],
  ['limit', '1000'],
];

const program = (id: string, name: string, updatedAt: number) => ({ id, name, weeks: 4, isTemplate: false, updatedAt });
const row = (kind: string, data: { id: string; updatedAt: number }) => ({ kind, id: data.id, data, updated_at: data.updatedAt });

async function push(step: string, user: string, space: string, rows: unknown[]) {
  const got = await call(step, user, { method: 'POST', path: 'rest/v1/rpc/push_records', body: { p_space: space, p_rows: rows } },
    'select * from public.push_records($1, $2::jsonb)', [space, JSON.stringify(rows)], { logical: { rpc: 'push_records', rows } });
  if (got) exchanges.at(-1)!.normalized = toRemote(got);
  return got;
}

async function pull(step: string, user: string, space: string, after: number, kinds: string[]) {
  const got = await call(step, user, { method: 'GET', path: 'rest/v1/records', query: pullQuery(after, kinds, space) },
    'select kind, id, data, updated_at, rev from public.records where space_id = $1 and rev > $2 and kind = any($3) order by rev limit 1000',
    [space, after, kinds], { logical: { table: 'records', after, limit: 1000, kinds } });
  if (got) exchanges.at(-1)!.normalized = toRemote(got);
  return got;
}

const spaces = (step: string, user: string) =>
  call(step, user, { method: 'POST', path: 'rest/v1/rpc/my_spaces', body: {} }, 'select * from public.my_spaces()', []);

it('exercises the native adapter calls against the real schema as two identities', async () => {
  users.set('a', await server.newUser());
  users.set('b', await server.newUser());
  users.set('trainer', await server.newUser('trainer'));
  users.set('client', await server.newUser('individual'));

  expect(await scalar('account type before choosing', 'a', 'my_account_type', {}, 'select public.my_account_type() as v', [])).toBeNull();
  expect(await scalar('choose individual', 'a', 'set_account_type', { p_type: 'individual' }, 'select public.set_account_type($1) as v', ['individual'])).toBe('individual');
  expect(await scalar('first choice wins', 'a', 'set_account_type', { p_type: 'trainer' }, 'select public.set_account_type($1) as v', ['trainer'])).toBe('individual');

  const made = await call('create personal space', 'a', { method: 'POST', path: 'rest/v1/rpc/create_space', body: { p_name: 'my programs', p_personal: true } },
    'select * from public.create_space($1, $2)', ['my programs', true]);
  const space = made![0]!.id as string;
  expect(made![0]!.personal).toBe(true);
  const again = await call('personal space is made once', 'a', { method: 'POST', path: 'rest/v1/rpc/create_space', body: { p_name: 'my programs', p_personal: true } },
    'select * from public.create_space($1, $2)', ['my programs', true]);
  expect(again?.[0]?.id ?? space).toBe(space);
  expect((await spaces('membership', 'a'))!.map((s) => [s.id, s.personal])).toEqual([[space, true]]);

  const first = program('p1', 'Program A', 1000);
  expect(await push('push accepted', 'a', space, [row('programs', first)])).toEqual([]);
  const pulled = await pull('pull from zero', 'a', space, 0, ['programs', 'days']);
  expect(pulled).toHaveLength(1);
  const rev = Number(pulled![0]!.rev);
  expect(await pull('pull past head', 'a', space, rev, ['programs', 'days'])).toEqual([]);

  const winner = await push('older push returns winner', 'a', space, [row('programs', program('p1', 'Older', 500))]);
  expect(winner!.map((r) => [r.id, (r.data as { name: string }).name, r.refused])).toEqual([['p1', 'Program A', null]]);
  const refused = await push('mismatched id is refused', 'a', space, [{ kind: 'programs', id: 'p2', data: program('other', 'X', 1100), updated_at: 1100 }]);
  expect(refused!.map((r) => [r.id, r.rev, r.refused])).toEqual([['p2', null, 'invalid']]);

  // Another identity can neither write nor read the space, even with its ID.
  expect(await push('other identity push', 'b', space, [row('programs', program('p9', 'Intruder', 2000))])).toBeUndefined();
  expect(exchanges.at(-1)!.status).toBe(403);
  expect(await pull('other identity pull', 'b', space, 0, ['programs'])).toEqual([]);
  expect(await spaces('other identity membership', 'b')).toEqual([]);

  const settings = { id: 'settings', unit: 'kg', updatedAt: 1000 };
  const accountRows = [row('accountSettings', settings)];
  const pushed = await call('account push', 'a', { method: 'POST', path: 'rest/v1/rpc/push_account_records', body: { p_rows: accountRows } },
    'select * from public.push_account_records($1::jsonb)', [JSON.stringify(accountRows)], { logical: { rpc: 'push_account_records', rows: accountRows } });
  exchanges.at(-1)!.normalized = toRemote(pushed!);
  for (const user of ['a', 'b']) {
    const got = await call(`account pull as ${user}`, user, { method: 'GET', path: 'rest/v1/account_records', query: pullQuery(0, ['accountSettings']) },
      'select kind, id, data, updated_at, rev from public.account_records where rev > $1 and kind = any($2) order by rev limit 1000',
      [0, ['accountSettings']], { logical: { table: 'account_records', after: 0, limit: 1000, kinds: ['accountSettings'] } });
    exchanges.at(-1)!.normalized = toRemote(got!);
    expect(got).toHaveLength(user === 'a' ? 1 : 0);
  }

  // A client cannot create a program in a trainer's space; removal ends membership.
  const coached = (await asUser(server.pg, users.get('trainer'), (tx) => tx.query<{ id: string; invite_code: string }>(`select * from public.create_space('test space')`))).rows[0]!;
  await asUser(server.pg, users.get('client'), (tx) => tx.query('select * from public.join_space($1)', [coached.invite_code]));
  expect((await spaces('client membership', 'client'))!.map((s) => [s.role, s.personal])).toEqual([['client', false]]);
  expect(await push('client cannot add a program', 'client', coached.id, [row('programs', program('c1', 'Client', 1200))])).toBeUndefined();
  expect(exchanges.at(-1)!.status).toBe(403);
  await asUser(server.pg, users.get('trainer'), (tx) => tx.query('select * from public.remove_client($1)', [coached.id]));
  expect(await spaces('client after removal', 'client')).toEqual([]);

  // Stable names for random identifiers, in order of first appearance.
  const names = new Map<string, string>();
  const uuid = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g;
  const stable = (v: unknown, key?: string): unknown => {
    if (key === 'invite_code' && typeof v === 'string') return 'INVITE';
    if (key === 'invite_expires_at' && typeof v === 'string') return '2000-01-01T00:00:00.000Z';
    if (typeof v === 'string') return v.replace(uuid, (m) => {
      if (!names.has(m)) names.set(m, `00000000-0000-4000-8000-${String(names.size + 1).padStart(12, '0')}`);
      return names.get(m)!;
    });
    if (Array.isArray(v)) return v.map((x) => stable(x));
    if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, stable(x, k)]));
    return v;
  };
  const document = { source: 'ios/scripts/account-sync.test.ts', schema: 'supabase/schema.sql', exchanges: stable(exchanges) };
  const text = `${JSON.stringify(document, null, 2)}\n`;
  if (process.env.ACCOUNT_CASES === 'write') writeFileSync(OUT, text);
  else expect(text).toBe(readFileSync(OUT, 'utf8'));
}, START_TIMEOUT_MS);
