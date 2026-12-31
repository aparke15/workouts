import 'fake-indexeddb/auto';
import { fork, spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { expect, it, vi } from 'vitest';
import { db, withoutSyncMark } from '../../src/db/db';
import * as sb from '../../src/sync/supabase';
import { syncNow, unsyncedCount } from '../../src/sync/runner';
import { getSyncStatus } from '../../src/sync/status';

// One throwaway schema shared by the web runner and the Swift sign-in test.
// No configured URL, email address or credential is used. On desktop the
// second client is a fresh IndexedDB. On a Mac request the real SQLite peer.
const native = process.env.WORKOUT_NATIVE_SIGN_IN === '1';
const email = 'web-peer@example.invalid';
const program = { id: 'web-p', name: 'Web plan', weeks: 4, notes: '', isTemplate: false, createdAt: 1, updatedAt: 10 };
const settings = { id: 'settings', unit: 'kg' as const, countdown: 5 as const, createdAt: 1, updatedAt: 10 };

async function swiftPeer(port: number) {
  const scratch = await mkdtemp(join(tmpdir(), 'workout-sign-in-'));
  try {
    const peer = spawn('swift', [
      'test', '--package-path', 'ios/WorkoutKit', '--scratch-path', scratch,
      '-Xswiftc', '-DWORKOUT_SIGN_IN_REHEARSAL', '--filter', 'MixedClientSignInTests',
    ], { stdio: 'inherit', env: { ...process.env, WORKOUT_LOOPBACK_PORT: String(port) }, timeout: 300_000 });
    const [code, signal] = await once(peer, 'close');
    if (code !== 0) throw new Error(`Swift sign-in rehearsal failed (${signal ?? code})`);
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
}

it(native ? 'web and Swift sync over loopback and exercise Google sign-in' : 'the web sign-in rehearsal round-trips a program and private settings', async () => {
  const server = fork(new URL('../../e2e/fake-supabase.ts', import.meta.url), [], {
    execArgv: [], env: { ...process.env, FAKE_SUPABASE_PORT: '0', FAKE_SUPABASE_SIGN_IN_REHEARSAL: '1' },
  });
  try {
    const [port] = await Promise.race([
      once(server, 'message', { signal: AbortSignal.timeout(60_000) }),
      once(server, 'exit').then(() => { throw new Error('local sign-in server exited before startup'); }),
    ]);
    if (typeof port !== 'number' || !Number.isInteger(port) || port <= 0 || port > 65535) throw new Error('invalid local port');
    const origin = 'http://127.0.0.1:' + port;
    const localFetch = globalThis.fetch;
    vi.stubGlobal('fetch', (input: RequestInfo | URL, init?: RequestInit) => {
      if (new URL(input instanceof Request ? input.url : input).origin !== origin) throw new Error('nonlocal request');
      return localFetch(input, { ...init, redirect: 'error' });
    });
    vi.stubGlobal('localStorage', undefined);
    vi.stubEnv('VITE_SUPABASE_URL', origin);
    vi.stubEnv('VITE_SUPABASE_ANON_KEY', 'fake-anon-key');

    // Require a fresh response on both sides of the email exchange. The
    // Swift client also tries a response already consumed by this browser.
    const sent = 'synthetic-captcha-web-send';
    await expect(sb.sendCode(email)).rejects.toThrow('Fresh verification required');
    await sb.sendCode(email, sent);
    await expect(sb.verifyCode(email, '123456', sent)).rejects.toThrow('Fresh verification required');
    await sb.verifyCode(email, '123456', 'synthetic-captcha-web-verify');
    await sb.setAccountType('individual');
    const space = await sb.createSpace('my programs', true);
    async function sync() {
      await syncNow();
      expect(getSyncStatus()).toMatchObject({ phase: 'idle', space: { id: space.id } });
      expect(await unsyncedCount()).toBe(0);
    }
    await sync();
    await db.programs.add({ ...program });
    await db.accountSettings.add({ ...settings });
    await sync();
    if (native) {
      await swiftPeer(port);
      // This browser still has its old copy. An earlier unsent edit must
      // lose to the newer offline change the phone sent after reopening.
      await db.programs.update(program.id, { name: 'Earlier web edit', updatedAt: 20 });
    } else {
      await db.delete();
      await db.open();
    }
    await sync();
    expect((await db.programs.toArray()).map(withoutSyncMark)).toEqual([
      native ? { ...program, name: 'Phone plan', updatedAt: 30 } : program,
    ]);
    expect((await db.accountSettings.toArray()).map(withoutSyncMark)).toEqual([
      native ? { ...settings, countdown: 10, updatedAt: 30 } : settings,
    ]);
    await sb.signOut();
    await expect(sb.verifyCode(email, '123456', 'synthetic-captcha-web-retry'))
      .rejects.toThrow('Token has expired or is invalid');
    if (native) {
      // A wrong email code also consumes its accompanying verification.
      await expect(sb.sendCode('other@example.invalid', 'synthetic-captcha-phone-wrong'))
        .rejects.toThrow('Fresh verification required');
    }
    await sb.sendCode('other@example.invalid', 'synthetic-captcha-other-send');
    await sb.verifyCode('other@example.invalid', '123456', 'synthetic-captcha-other-verify');
    expect(await sb.accountRemote.pull(0, 10, ['accountSettings'])).toEqual([]);
    expect(await sb.supabaseRemote(space.id).pull(0, 10, ['programs'])).toEqual([]);
    await sb.signOut();
  } finally {
    server.kill();
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
    await db.delete();
  }
}, native ? 390_000 : 90_000);
