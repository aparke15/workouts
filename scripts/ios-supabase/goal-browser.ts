// A fast desktop check of the real UI bundle before the Swift/Supabase
// rehearsal. Uses isolated Chromium profiles and in-memory PGlite only.
import { fork } from 'node:child_process';
import { once } from 'node:events';
import { isDeepStrictEqual } from 'node:util';
import { signIn, check, withPeers } from './browser.ts';
import { prepareGoals } from './goal-scenario.ts';

const child = fork(new URL('../../e2e/fake-supabase.ts', import.meta.url), [], {
  execArgv: [], env: { PATH: process.env.PATH, FAKE_SUPABASE_PORT: '0', FAKE_SUPABASE_GOAL_REHEARSAL: '1' },
});
try {
  const [port] = await Promise.race([
    once(child, 'message', { signal: AbortSignal.timeout(60_000) }),
    once(child, 'exit').then(() => { throw new Error('Private rehearsal server did not start'); }),
  ]);
  check(Number.isSafeInteger(port) && port >= 1024 && port < 65536, 'Invalid local port');
  const stack = { api: 'http://127.0.0.1:' + port, publicKey: 'fake-anon-key', mail: '' };
  const code = async () => '123456'; // e2e/fake-supabase.ts
  await withPeers(stack, async (web, phone) => {
    await signIn(web, 'owner@example.invalid', code);
    await signIn(phone, 'other@example.invalid', code);
    const goals = await prepareGoals(web, phone, stack);
    await phone.evaluate(() => window.workoutPeer.signOut());
    await signIn(phone, 'owner@example.invalid', code);
    await phone.evaluate(({ space, slot }) => window.goalPeer.snapshot(space, slot), { space: goals.space, slot: goals.slot });
    await goals.legacy();
    await phone.evaluate(slot => window.goalPeer.clear(slot), goals.slot);
    // Simulate an incompatible service only in the desktop stand-in.
    // The native-stack scenario never replaces a PostgREST answer.
    const requests: string[] = [];
    const endpoint = stack.api + '/rest/v1/**';
    await web.route(endpoint, async route => {
      const path = new URL(route.request().url()).pathname;
      requests.push(path);
      if (path === '/rest/v1/rpc/goal_protocol') {
        return route.fulfill({ json: { web: 2, iphone: 1, server: 2 } });
      }
      return route.abort();
    });
    await web.evaluate(({ space, slot }) => window.goalPeer.paused(space, slot), { space: goals.space, slot: goals.slot });
    check(requests.length === 1 && requests[0] === '/rest/v1/rpc/goal_protocol', 'Read or write before compatibility');
    await web.unroute(endpoint);
    await goals.switchAccounts(owner => signIn(web, owner ? 'owner@example.invalid' : 'other@example.invalid', code));
    // In this desktop rehearsal the second Chromium profile acts as the
    // phone. Edit again while the user has the real comparison open.
    await web.evaluate(slot => window.goalPeer.review(slot), goals.slot);
    const open = web.getByRole('button', { name: 'review goals', exact: true });
    const sheet = web.getByRole('dialog', { name: 'review goals' });
    const confirm = sheet.getByRole('button', { name: 'confirm choices and sync' });
    const local = sheet.getByRole('radio', { name: /keep this device.*manual 95 lb/ });
    await open.click();
    await local.check();
    check(await confirm.isEnabled(), 'The original selection never became actionable');
    await phone.evaluate(slot => window.goalPeer.change(slot, 85), goals.slot);
    const read = () => phone.evaluate(({ space, slot }) => window.goalPeer.snapshot(space, slot),
      { space: goals.space, slot: goals.slot });
    const changed = await read();
    check(changed.weight === 85, 'Missing peer edit');
    await confirm.click();
    await sheet.waitFor({ state: 'hidden' });
    await open.click();
    const updated = sheet.getByRole('radio', { name: /use server.*manual 85 lb/ });
    check(await confirm.isDisabled() && !await local.isChecked() && !await updated.isChecked(),
      'The stale answer carried into the replacement comparison');
    check(isDeepStrictEqual(await read(), changed), 'A stale browser choice changed the training records');
    await sheet.getByRole('button', { name: 'cancel' }).click();
    console.log('A competing edit replaced the stale web comparison with both new choices unselected');
    await phone.evaluate(slot => window.goalPeer.clear(slot), goals.slot);
    await goals.reviewClear();
    await goals.compare(null);
    await goals.keepBoth(page => signIn(page, 'owner@example.invalid', code));
  }, 'goals');
} finally {
  if (child.connected) child.disconnect();
}
