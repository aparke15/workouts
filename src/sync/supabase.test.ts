import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest';
import { ACCOUNT_BLOCKED, CHECK_REFUSED, sendCode, signInWithGoogleToken, spaceRecords, verifyCode } from './supabase';

/*
 * The one thing the other sync tests can't show (they reach the database without PostgREST): one
 * answer holds only so many rows, and says nothing about the rest.
 */

interface Row {
  kind: string;
  id: string;
  data: { id: string };
  updated_at: number;
  rev: number;
}
/** `n` rows, ids and times in rev order, but not stored in it: a database answers in any order unless asked. */
const rows = (n: number): Row[] => {
  const sorted = Array.from({ length: n }, (_, i) => ({ kind: 'setLogs', id: `l${i}`, data: { id: `l${i}` }, updated_at: 1000 + i, rev: i + 1 }));
  // 7919 is prime and larger than any n here, so this visits each row once.
  return sorted.map((_, i) => sorted[(i * 7919) % n]!);
};

/** Supabase's default "max rows". */
const MAX_ROWS = 1000;
let table: Row[] = [];
let requests = 0;
/** The `order` each request asked for. */
const orders = new Set<string | null>();
/** Runs after an answer, before the next request. */
let meanwhile = () => {};

/** PostgREST, as far as `spaceRecords` asks of it: rev and updated_at filters, order by rev if asked, limit and max rows. */
async function postgrest(input: string | URL | Request): Promise<Response> {
  requests++;
  const q = new URL(input instanceof Request ? input.url : input).searchParams;
  const above = (name: string) => Number(q.get(name)?.replace('gt.', '') ?? -1);
  const match = table.filter((r) => r.rev > above('rev') && r.updated_at > above('updated_at'));
  orders.add(q.get('order'));
  if (q.get('order') === 'rev.asc') match.sort((a, b) => a.rev - b.rev);
  const page = match.slice(0, Math.min(Number(q.get('limit')), MAX_ROWS));
  meanwhile();
  return new Response(JSON.stringify(page), { headers: { 'content-type': 'application/json' } });
}

beforeAll(() => {
  vi.stubEnv('VITE_SUPABASE_URL', 'http://supabase.test');
  vi.stubEnv('VITE_SUPABASE_ANON_KEY', 'anon');
  vi.stubGlobal('fetch', postgrest);
});
afterAll(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

const holding = (n: number) => {
  [table, requests, meanwhile] = [rows(n), 0, () => {}];
};
const read = async (since?: number) => (await spaceRecords('s', ['setLogs'], since)).map((r) => r.id);

describe("a client's records", () => {
  it('come in one request when they fit', async () => {
    holding(800);
    expect(await read()).toHaveLength(800);
    expect(requests).toBe(1);
  });

  it('all come when there are more than one answer holds, asked for in rev order', async () => {
    holding(2500);
    orders.clear();
    expect(new Set(await read()).size).toBe(2500);
    expect([...orders]).toEqual(['rev.asc']);
    expect(requests).toBe(3);
    expect(await read(1000 + 999)).toHaveLength(1500);
    holding(1000);
    expect(await read()).toHaveLength(1000);
  });

  it('come once each when one changes between two pages', async () => {
    holding(1500);
    meanwhile = () => {
      if (requests === 1) table.find((r) => r.id === 'l0')!.rev = 1501;
    };
    const got = await spaceRecords('s', ['setLogs']);
    expect(got).toHaveLength(1500);
    expect(got.find((r) => r.id === 'l0')!.rev).toBe(1501);
  });
});

it("a refused CAPTCHA answer and a blocked account are said in the app's own words, any other refusal in the server's", async () => {
  const refuse = (error_code: string, msg: string) => vi.stubGlobal('fetch', async () => Response.json({ code: 400, error_code, msg }, { status: 400 }));
  refuse('captcha_failed', 'captcha protection: request disallowed (timeout-or-duplicate)');
  await expect(sendCode('a@example.invalid', 'used')).rejects.toThrow(CHECK_REFUSED);
  refuse('user_banned', 'User is banned');
  await expect(verifyCode('a@example.invalid', '123456')).rejects.toThrow(ACCOUNT_BLOCKED);
  await expect(signInWithGoogleToken('token', 'nonce')).rejects.toThrow(ACCOUNT_BLOCKED);
  refuse('email_address_invalid', 'Email address is invalid');
  await expect(sendCode('a@example.invalid', 'new')).rejects.toThrow('Email address is invalid');
  vi.stubGlobal('fetch', postgrest);
});
