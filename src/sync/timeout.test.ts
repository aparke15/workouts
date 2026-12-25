import 'fake-indexeddb/auto';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { db, SHOWN_SPACE, setSetting } from '../db/db';
import type { SpaceInfo } from './status';

/*
 * A request the server never answers, made while holding the lock every tab's sync waits for
 * (acrossTabs.ts): it has to end, or no other tab syncs or restores again.
 */

vi.mock('./config', () => ({ syncConfigured: () => true }));

const LIMIT = 30_000;
const home: SpaceInfo = { id: 'home', name: 'home', role: 'trainer', personal: true, members: 1 };
const json = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'content-type': 'application/json' } });

/** Requests by the last part of their path. */
let asked: string[];
/** Requests to this path are never answered. */
let silent: string | undefined;
/** What the server stores, by id, and how many pushes carried it. */
let stored: Map<string, number>;

/** Settles only when the request is given up, as a real fetch does. */
const never = (signal?: AbortSignal | null) =>
  new Promise<never>((_, reject) => signal?.addEventListener('abort', () => reject(signal.reason as Error)));

async function server(input: string | URL | Request, init?: RequestInit): Promise<Response> {
  const path = new URL(input instanceof Request ? input.url : input).pathname.split('/').pop()!;
  asked.push(path);
  if (path === 'push_records') {
    // It arrives, whether or not the answer does.
    for (const r of (JSON.parse(String(init?.body)) as { p_rows: { id: string }[] }).p_rows) stored.set(r.id, (stored.get(r.id) ?? 0) + 1);
  }
  if (path === silent) return never(init?.signal);
  if (path === 'my_spaces') return json([{ id: 'home', name: 'home', invite_code: null, invite_expires_at: null, personal: true, trainer_email: null, role: 'trainer', members: 1 }]);
  if (path === 'my_account_type') return json('trainer');
  return json([]);
}

/** Lets the time limit pass at once, and nothing else: IndexedDB needs its own timers. */
let expire: () => void;

async function load() {
  vi.resetModules();
  const dbs = await import('../db/db');
  const [runner, tabs, sb, status] = await Promise.all([import('./runner'), import('./acrossTabs'), import('./supabase'), import('./status')]);
  return { db: dbs.db, ...runner, ...tabs, sb, getSyncStatus: status.getSyncStatus };
}

beforeEach(async () => {
  [asked, silent, stored] = [[], undefined, new Map()];
  const held = new Map([
    ['sb-supabase-auth-token', JSON.stringify({ access_token: 'a', refresh_token: 'r', token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 36_000, user: { id: 'ann' } })],
  ]);
  vi.stubGlobal('localStorage', { getItem: (k: string) => held.get(k) ?? null, setItem: (k: string, v: string) => void held.set(k, v), removeItem: (k: string) => void held.delete(k) });
  vi.stubEnv('VITE_SUPABASE_URL', 'https://supabase.test');
  vi.stubEnv('VITE_SUPABASE_ANON_KEY', 'anon');
  vi.stubGlobal('fetch', server);
  const limits: (() => void)[] = [];
  const real = globalThis.setTimeout;
  vi.stubGlobal('setTimeout', (fn: () => void, ms?: number, ...rest: unknown[]) => (ms === LIMIT ? (limits.push(fn), 0) : real(fn, ms, ...rest)));
  expire = () => limits.splice(0).forEach((fn) => fn());
  await db.delete();
  await db.open();
  await setSetting(SHOWN_SPACE, JSON.stringify(home));
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

const asking = (path: string) => vi.waitFor(() => expect(asked).toContain(path));

it.each(['my_spaces', 'push_records', 'records', 'library_list'])('a sync whose %s request is never answered lets go of the lock, and a restore waiting for it goes ahead', async (path) => {
  const app = await load();
  // Nothing in the way first, so the space is loaded.
  await app.syncNow();
  await app.db.settings.delete('library.fetchedAt');
  await app.db.programs.put({ id: 'p', createdAt: 1, updatedAt: 1, name: 'block', weeks: 1, notes: '', isTemplate: false });
  asked = [];
  silent = path;
  const sync = app.syncNow();
  await asking(path);
  const restore = vi.fn(async () => 'restored');
  const restoring = app.acrossTabs(restore);
  await new Promise((r) => setTimeout(r, 50));
  expect(restore).not.toHaveBeenCalled();

  const before = asked.filter((a) => a === path).length;
  expire();
  expect(await restoring).toBe('restored');
  await sync;
  // Given up on, not tried again on the spot: that would hold the lock for as long again.
  expect(asked.filter((a) => a === path)).toHaveLength(before);
});

it('a push whose answer never came is sent again as the same record, and is then settled', async () => {
  const app = await load();
  await app.syncNow();
  await app.db.programs.put({ id: 'p', createdAt: 1, updatedAt: 1, name: 'block', weeks: 1, notes: '', isTemplate: false });
  asked = [];
  silent = 'push_records';
  const sync = app.syncNow();
  await asking('push_records');
  expire();
  await sync;
  expect(app.getSyncStatus()).toMatchObject({ phase: 'error', message: "couldn't reach the server. it will try again." });
  expect(await app.unsyncedCount()).toBe(1);

  silent = undefined;
  await app.syncNow();
  expect(app.getSyncStatus().phase).toBe('idle');
  expect(await app.unsyncedCount()).toBe(0);
  expect([...stored]).toEqual([['p', 2]]);
});

it('exercise suggestions waiting to go up are held back after one goes unanswered', async () => {
  const app = await load();
  const { readOutbox, writeOutbox } = await import('../db/library');
  const suggestion = (name: string) => ({ name, metric: 'weight_reps' as const, muscles: [], equipment: [] });
  await writeOutbox([suggestion('one'), suggestion('two'), suggestion('three')]);
  silent = 'library_submit';
  const sync = app.syncNow();
  await asking('library_submit');
  expire();
  await sync;
  expect(asked.filter((a) => a === 'library_submit')).toHaveLength(1);
  expect((await readOutbox()).map((s) => s.name)).toEqual(['one', 'two', 'three']);
});

it('an answer that stops partway is given up on too', async () => {
  const { sb } = await load();
  vi.stubGlobal('fetch', async (_: unknown, init?: RequestInit) =>
    new Response(new ReadableStream({ start: (c) => init?.signal?.addEventListener('abort', () => c.error(init.signal!.reason)) })));
  const list = sb.mySpaces();
  await new Promise((r) => setTimeout(r, 20));
  expire();
  await expect(list).rejects.toThrow('the network took too long to answer');
});

it("adding a client has no limit: it isn't made under the lock, and trying again would add another", async () => {
  const { sb } = await load();
  silent = 'create_space';
  const settled = vi.fn();
  void sb.createSpace('ann').then(settled, settled);
  await asking('create_space');
  expire();
  await new Promise((r) => setTimeout(r, 20));
  expect(settled).not.toHaveBeenCalled();
  // The account's own space is made at most once, whatever is sent.
  const own = sb.createSpace('my programs', true);
  await vi.waitFor(() => expect(asked).toHaveLength(2));
  expire();
  await expect(own).rejects.toThrow('the network took too long to answer');
});
