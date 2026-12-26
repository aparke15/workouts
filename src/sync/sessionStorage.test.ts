import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

/*
 * Offline, who is signed in is read straight from where supabase-js keeps the session. When
 * localStorage is full, supabase-js keeps it in memory instead, and the read must look there too.
 */

const KEY = 'sb-supabase-auth-token';
const session = (id: string) => JSON.stringify({ access_token: 'a', refresh_token: 'r', expires_at: 0, user: { id } });

/** A localStorage that reads, and refuses every write unless `writes` (full when it doesn't). */
function storage(writes: boolean): Storage {
  const held = new Map<string, string>();
  return {
    get length() {
      return held.size;
    },
    key: (i) => [...held.keys()][i] ?? null,
    getItem: (k) => held.get(k) ?? null,
    setItem: (k, v) => {
      if (!writes) throw new DOMException('quota exceeded', 'QuotaExceededError');
      held.set(k, v);
    },
    removeItem: (k) => void held.delete(k),
    clear: () => held.clear(),
  };
}

async function load(local: Storage) {
  vi.resetModules();
  vi.stubEnv('VITE_SUPABASE_URL', 'https://supabase.test');
  vi.stubEnv('VITE_SUPABASE_ANON_KEY', 'anon');
  vi.stubGlobal('localStorage', local);
  const sb = await import('./supabase');
  // The storage supabase-js itself keeps the session in.
  const used = (sb.supabase()!.auth as unknown as { storage: { setItem(k: string, v: string): unknown } }).storage;
  return { sb, used };
}

beforeEach(() => vi.stubGlobal('fetch', () => Promise.reject(new Error('offline'))));
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('who is signed in, read offline', () => {
  it('is read from localStorage, where supabase-js keeps the session', async () => {
    const local = storage(true);
    const { sb, used } = await load(local);
    await used.setItem(KEY, session('ann'));
    expect(local.getItem(KEY)).not.toBeNull();
    expect(sb.storedUserId()).toBe('ann');
  });

  it('is read from memory when localStorage is full, as supabase-js keeps it there', async () => {
    const { sb, used } = await load(storage(false));
    await used.setItem(KEY, session('ann'));
    expect(sb.storedUserId()).toBe('ann');
  });

  it('is nobody when the session kept is unreadable, as supabase-js takes it', async () => {
    const local = storage(true);
    const { sb } = await load(local);
    local.setItem(KEY, '{');
    expect(sb.storedUserId()).toBeUndefined();
    expect(await sb.currentUser()).toBeNull();
  });

  it('is nobody when no session is kept', async () => {
    const { sb } = await load(storage(false));
    expect(sb.storedUserId()).toBeUndefined();
  });
});

it("an expired session that can't be renewed on start is still whoever's it is, not signed out", async () => {
  vi.useFakeTimers();
  try {
    const local = storage(true);
    local.setItem(KEY, JSON.stringify({ ...(JSON.parse(session('ann')) as object), expires_at: 1 }));
    const { sb } = await load(local);
    const heard: (string | undefined)[] = [];
    const stop = sb.onAuthChange((id) => void heard.push(id));
    await vi.advanceTimersByTimeAsync(60_000); // supabase-js's retries
    stop();
    expect(heard).toEqual(['ann']);
  } finally {
    vi.useRealTimers();
  }
});
