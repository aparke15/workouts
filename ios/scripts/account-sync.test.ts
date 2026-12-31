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
  /** Coaching only: the ScopedRequest that must build this call (SupabaseCoaching.swift). */
  scoped?: { operation: string; body: unknown };
  /** Coaching only: the named refusal the adapter answers with in place of the server's text. */
  refusal?: string;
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
    // Coaching tells two refusals apart by their message, so those are recorded in full.
    const response = extra.scoped ? { code, message: (error as Error).message } : { code };
    exchanges.push({ step, user, request, status, response, ...extra });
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

  // ---------- coaching (SupabaseCoaching.swift) ----------
  users.set('late', await server.newUser('individual'));
  const coaching = (step: string, user: string, operation: string, body: Record<string, unknown>, fn: string, args: Record<string, unknown>, extra: Partial<Exchange> = {}) =>
    call(step, user, { method: 'POST', path: `rest/v1/rpc/${fn}`, body: args }, `select * from public.${fn}(${Object.keys(args).map((k, i) => `${k} => $${i + 1}`).join(', ')})`,
      Object.values(args), { scoped: { operation: `coaching.${operation}`, body }, ...extra });
  // PostgREST answers a set of scalars with a plain list, and a void function with 204 and no body.
  const ids = async (step: string, user: string, operation: string, fn: string) => {
    const rows = await coaching(step, user, operation, {}, fn, {});
    const list = rows!.map((r) => Object.values(r)[0]);
    exchanges.at(-1)!.response = list;
    return list;
  };
  const share = async (step: string, user: string, operation: string, fn: string, space: string, on: boolean) => {
    const rows = await coaching(step, user, operation, { space, on }, fn, { p_space: space, p_on: on });
    if (rows) Object.assign(exchanges.at(-1)!, { status: 204, response: null });
    return rows !== undefined;
  };
  const status = () => exchanges.at(-1)!.status;

  const created = (await coaching('coaching: add a client', 'trainer', 'createClient', { name: 'Sam' }, 'create_space', { p_name: 'Sam', p_personal: false }))![0]!;
  const client = created.id as string;
  expect([created.name, created.role, created.members]).toEqual(['Sam', 'trainer', 1]);
  expect(await coaching('coaching: an individual cannot add a client', 'client', 'createClient', { name: 'X' }, 'create_space', { p_name: 'X', p_personal: false })).toBeUndefined();
  expect(status()).toBe(403);

  const join = (step: string, user: string, code: string, extra: Partial<Exchange> = {}) => coaching(step, user, 'join', { code }, 'join_space', { p_code: code }, extra);
  expect(await join('coaching: wrong code', 'client', '0000000000000000')).toEqual([]);
  const code = created.invite_code as string;
  // The recorded code is replaced with a fixed one below, in the request too.
  await server.pg.query(`update public.spaces set invite_expires_at = now() - interval '1 minute' where id = $1`, [client]);
  expect(await join('coaching: expired code', 'client', code, { refusal: 'expired' })).toBeUndefined();
  await server.pg.query(`update public.spaces set invite_expires_at = now() + interval '1 day' where id = $1`, [client]);
  expect((await join('coaching: join', 'client', code))!.map((s) => [s.id, s.role, s.invite_code])).toEqual([[client, 'client', null]]);
  expect(await join('coaching: used code', 'late', code, { refusal: 'used' })).toBeUndefined();
  await server.pg.query('insert into public.join_attempts (user_id) select $1 from generate_series(1, 10)', [users.get('late')]);
  expect(await join('coaching: too many wrong codes', 'late', '0000000000000000', { refusal: 'limit' })).toBeUndefined();
  expect((await coaching('coaching: spaces', 'trainer', 'spaces', {}, 'my_spaces', {}))!.map((s) => [s.name, s.members])).toContainEqual(['Sam', 2]);

  const mine = [
    row('bodyEntries', { id: 'body-1', date: '2026-12-10', unit: 'kg', weight: 80, updatedAt: 2000 } as never),
    row('checkIns', { id: 'checkin-2026-12-13', weekStart: '2026-12-13', sleep: 4, updatedAt: 2000 } as never),
  ];
  await asUser(server.pg, users.get('client'), (tx) => tx.query('select * from public.push_account_records($1::jsonb)', [JSON.stringify(mine)]));
  const body = (step: string, user: string) => coaching(step, user, 'sharedBodyEntries', { space: client }, 'shared_body_entries', { p_space: client });
  const checkIns = (step: string, user: string) => coaching(step, user, 'sharedCheckIns', { since: '2026-12-06' }, 'shared_check_ins', { p_since: '2026-12-06' });
  expect(await body('coaching: body weight before sharing', 'trainer')).toEqual([]);
  expect(await checkIns('coaching: check-ins before sharing', 'trainer')).toEqual([]);
  expect(await share('coaching: share body weight', 'client', 'setBodyShare', 'set_body_share', client, true)).toBe(true);
  expect(await share('coaching: share check-ins', 'client', 'setCheckInShare', 'set_check_in_share', client, true)).toBe(true);
  expect(await share('coaching: a trainer cannot share for a client', 'trainer', 'setBodyShare', 'set_body_share', client, true)).toBe(false);
  expect(status()).toBe(403);
  expect(await ids('coaching: body shares', 'client', 'bodyShares', 'my_body_shares')).toEqual([client]);
  expect(await ids('coaching: check-in shares', 'client', 'checkInShares', 'my_check_in_shares')).toEqual([client]);
  expect((await body('coaching: shared body weight', 'trainer'))!.map((r) => r.id)).toEqual(['body-1']);
  expect((await checkIns('coaching: shared check-ins', 'trainer'))!.map((r) => [r.space_id, r.id])).toEqual([[client, 'checkin-2026-12-13']]);
  expect(await body('coaching: a client cannot read shares', 'client')).toBeUndefined();
  expect(status()).toBe(403);
  expect(await share('coaching: stop sharing check-ins', 'client', 'setCheckInShare', 'set_check_in_share', client, false)).toBe(true);
  expect(await checkIns('coaching: check-ins after stopping', 'trainer')).toEqual([]);

  const assign = async (step: string, user: string, rows: unknown[]) => {
    const got = await coaching(step, user, 'push', { space: client, rows }, 'push_records', { p_space: client, p_rows: JSON.stringify(rows) });
    const last = exchanges.at(-1)!;
    last.request.body = { p_space: client, p_rows: rows };
    if (got) last.normalized = toRemote(got);
    return got;
  };
  expect(await assign('coaching: assign', 'trainer', [row('programs', program('copy', 'Copy', 3000))])).toEqual([]);
  const partly = await assign('coaching: assign, one refused', 'trainer', [
    { kind: 'programs', id: 'bad', data: program('other', 'X', 3000), updated_at: 3000 },
    row('programs', program('copy-2', 'Copy 2', 3000)),
  ]);
  expect(partly!.map((r) => [r.id, r.refused])).toEqual([['bad', 'invalid']]);
  expect(await assign('coaching: a stranger cannot assign', 'b', [row('programs', program('copy', 'Copy', 4000))])).toBeUndefined();
  expect(status()).toBe(403);
  const read = async (step: string, user: string, since?: number) => {
    const kinds = ['programs', 'programStates'];
    const query = pullQuery(0, kinds, client);
    if (since !== undefined) query.splice(4, 0, ['updated_at', `gt.${since}`]);
    const got = await call(step, user, { method: 'GET', path: 'rest/v1/records', query },
      'select kind, id, data, updated_at, rev from public.records where space_id = $1 and kind = any($2) and updated_at > $3 order by rev limit 1000',
      [client, kinds, since ?? -1], { scoped: { operation: 'coaching.records', body: { space: client, kinds, after: 0, ...(since === undefined ? {} : { since }) } } });
    exchanges.at(-1)!.normalized = toRemote(got!);
    return got;
  };
  expect((await read("coaching: a client's records", 'trainer'))!.map((r) => r.id).sort()).toEqual(['copy', 'copy-2']);
  expect(await read("coaching: a client's recent records", 'trainer', 3000)).toEqual([]);
  expect(await read('coaching: a stranger reads nothing', 'b')).toEqual([]);

  expect(await coaching('coaching: a client cannot renew the code', 'client', 'newInviteCode', { space: client }, 'new_invite_code', { p_space: client })).toBeUndefined();
  expect(status()).toBe(403);
  const renewed = (await coaching('coaching: new code', 'trainer', 'newInviteCode', { space: client }, 'new_invite_code', { p_space: client }))![0]!;
  expect(renewed.invite_code).not.toBe(code);
  const removed = (await coaching('coaching: remove the client', 'trainer', 'removeClient', { space: client }, 'remove_client', { p_space: client }))![0]!;
  expect(removed.members).toBe(1);
  expect(await body('coaching: body weight after removal', 'trainer')).toEqual([]);
  expect(await ids('coaching: shares after removal', 'client', 'bodyShares', 'my_body_shares')).toEqual([]);

  // ---------- shared exercise library (LibrarySync.swift) ----------
  const listed = (step: string, user: string) =>
    call(step, user, { method: 'POST', path: 'rest/v1/rpc/library_list', body: {} }, 'select * from public.library_list()', [], { scoped: { operation: 'library.list', body: {} } });
  const submit = async (step: string, user: string, item: { name: string; metric: string; muscles: string[]; mains: number; equipment: string[]; howto?: object }, extra: Partial<Exchange> = {}) => {
    const got = await call(step, user, { method: 'POST', path: 'rest/v1/rpc/library_submit' }, 'select * from public.library_submit(p_name => $1, p_metric => $2, p_muscles => $3, p_equipment => $4, p_mains => $5, p_howto => $6)',
      [item.name, item.metric, item.muscles, item.equipment, item.mains, item.howto ? JSON.stringify(item.howto) : null], { scoped: { operation: 'library.submit', body: item }, ...extra });
    exchanges.at(-1)!.request.body = { p_name: item.name, p_metric: item.metric, p_muscles: item.muscles, p_equipment: item.equipment, p_mains: item.mains, p_howto: item.howto ?? null };
    return got;
  };
  const twist = { name: 'Synthetic corner twist', metric: 'weight_reps', muscles: ['obliques', 'abs'], mains: 2, equipment: ['barbell'], howto: { setup: ['Wedge the bar in a corner.'], steps: ['Turn to one hip.'], cues: [], mistakes: [] } };
  expect(await listed('library: empty', 'a')).toEqual([]);
  expect((await submit('library: suggest', 'a', twist))!.map((r) => [r.name, r.status, r.mine, r.mains])).toEqual([['Synthetic corner twist', 'pending', true, 2]]);
  expect(await submit('library: suggest without extras', 'a', { name: 'Synthetic hold', metric: 'time', muscles: [], mains: 1, equipment: [] })).toHaveLength(1);
  expect((await listed('library: own suggestions', 'a'))!.map((r) => r.status)).toEqual(['pending', 'pending']);
  expect(await listed('library: nobody else sees them before review', 'b')).toEqual([]);
  await server.pg.query(`update public.library_exercises set status = 'approved' where key = 'synthetic corner twist'`);
  expect((await listed('library: approved for everyone', 'b'))!.map((r) => [r.name, r.mine])).toEqual([['Synthetic corner twist', false]]);
  await server.pg.query(`insert into public.library_exercises (key, name, metric, created_by) select 'filler ' || n, 'filler ' || n, 'time', $1 from generate_series(1, 20) n`, [users.get('b')]);
  expect(await submit('library: over the daily limit', 'b', { name: 'Synthetic late', metric: 'time', muscles: [], mains: 1, equipment: [] }, { refusal: 'drop' })).toBeUndefined();
  expect((exchanges.at(-1)!.response as { code: string }).code).toBe('54000');

  // ---------- leaving and deleting (LiveSync.swift) ----------
  const depart = (step: string, user: string, operation: string, action: string, stay: unknown) =>
    call(`depart: ${step}`, user,
      { method: 'POST', path: 'rest/v1/rpc/depart_space', body: { p_operation: operation, p_action: action, p_space: client, p_membership: stay } },
      'select * from public.depart_space($1, $2, $3, $4)', [operation, action, client, stay]);
  const answer = (operation: string, accepted: boolean) => [{ operation, accepted }];
  const joinAgain = async (inviteCode: unknown) =>
    (await asUser(server.pg, users.get('client'), (tx) => tx.query<{ membership: string }>('select * from public.join_space($1)', [inviteCode]))).rows[0]!.membership;
  const [left, late, gone] = [crypto.randomUUID(), crypto.randomUUID(), crypto.randomUUID()];
  const stay = await joinAgain(removed.invite_code);
  expect(await depart('leave', 'client', left, 'leave', stay)).toEqual(answer(left, true));
  expect(await depart('the same operation again', 'client', left, 'leave', stay)).toEqual(answer(left, true));
  const reopened = (await asUser(server.pg, users.get('trainer'), (tx) => tx.query<{ id: string; invite_code: string; membership: string }>('select * from public.my_spaces()'))).rows.find((s) => s.id === client)!;
  const next = await joinAgain(reopened.invite_code);
  expect(next).not.toBe(stay);
  expect(await depart('the same operation after joining again', 'client', left, 'leave', stay)).toEqual(answer(left, true));
  expect((await spaces('still a member after the repeat', 'client'))!.map((s) => s.membership)).toEqual([next]);
  expect(await depart('a client cannot delete', 'client', late, 'deleteSpace', next)).toEqual(answer(late, false));
  expect(await depart('delete', 'trainer', gone, 'deleteSpace', reopened.membership)).toEqual(answer(gone, true));
  expect(await depart('the same deletion again', 'trainer', gone, 'deleteSpace', reopened.membership)).toEqual(answer(gone, true));

  // Stable names for random identifiers, in order of first appearance.
  const names = new Map<string, string>();
  const uuid = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g;
  const stable = (v: unknown, key?: string): unknown => {
    if ((key === 'invite_code' || ((key === 'code' || key === 'p_code') && v === code)) && typeof v === 'string') return 'INVITE';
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
