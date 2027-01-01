import { randomUUID } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import { isDeepStrictEqual } from 'node:util';
import { edgeCases, webReuse } from './edges.ts';
import { check, compare, signIn, withPeers } from './browser.ts';
import { strangerPasswords } from './passwords.ts';
import { runPhone } from './phone.ts';
import { expirySeconds, inbox, TestFailure, withStack } from './stack.ts';

const synthetic = () => randomUUID() + '@example.invalid';

async function run() {
  // The queue wrapper creates a new simulator and always retires it.
  const simulator = process.argv[2];
  check(process.argv.length <= 3 && (!simulator || /^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/.test(simulator)),
    'Expected a temporary simulator identifier from the verification runner');
  check(process.platform === 'darwin' && process.arch === 'arm64',
    'Run the native Supabase and Swift test on an Apple silicon Mac');
  await withStack(async (stack, scratch, control) => {
    const read = inbox(stack.mail);
    const owner = synthetic();
    const other = synthetic();
    const expired = synthetic();
    await withPeers(stack, async (web, trainer, spare, guest) => {
      console.log('Testing isolated browser sign-in, wrong answers and single-use codes');
      // Age a third code during the Swift build. Never change the host clock.
      await trainer.evaluate(address => window.workoutPeer.send(address), expired);
      const oldCode = await read(expired);
      const expires = Date.now() + (expirySeconds + 2) * 1000;
      const spent = await signIn(web, owner, read);
      await trainer.evaluate(([address, code]) => window.workoutPeer.rejectCode(address, code), [owner, spent] as const);
      const personal = await web.evaluate(() => window.workoutPeer.seed());
      const initial = await compare(web, personal);
      console.log('Browser seed, tombstone and private settings matched PostgREST', initial);
      await signIn(trainer, other, read);
      const client = await trainer.evaluate(id => window.workoutPeer.newTrainer(id), personal);
      console.log('Trainer isolation passed. Starting Swift against the same local database');
      // These run beside the first phone test, because they mostly wait.
      const reuse = webReuse(spare, synthetic(), read);
      const passwords = strangerPasswords(guest, stack, read, control);
      for (const started of [reuse, passwords]) started.catch(() => {}); // Reported where it's awaited.
      let last = initial;
      let second = '';
      const logs = () => web.evaluate(id => window.workoutPeer.logRevisions(id), personal);
      let delivered: Awaited<ReturnType<typeof logs>> = [];
      await runPhone(stack, scratch, simulator, owner, other, {
        code: () => read(owner),
        edit: async () => {
          await web.evaluate(() => window.workoutPeer.edit());
          console.log('Resumed a partially downloaded program. Competing web edits committed');
        },
        compare: async data => {
          last = await compare(web, personal, JSON.parse(data));
          check(last.spaceCursor > initial.spaceCursor && last.accountCursor > initial.accountCursor, 'Cursors stalled');
          console.log('Swift, browser and server matched after competing edits and refresh', last);
        },
        logout: async () => {
          // The phone has an unsent workout and edits. End its session from web.
          await web.evaluate(() => window.workoutPeer.signOut());
          // The phone can reach owner recovery within one second of its first
          // sign-in. Wait out the local OTP resend window before it tries again.
          await delay(1_100);
        },
        other: () => read(other),
        reclaim: () => read(owner),
        delivered: async () => {
          // Respect the one-second OTP resend window in the isolated config.
          await delay(1_100);
          await signIn(web, owner, read);
          // The server committed both sets, but Swift lost its reply. Check
          // the actual per-row revisions now, before allowing a retry.
          delivered = await logs();
          check(delivered.length === 2 && delivered.every(row => row.rev > 0), 'Missing committed sets');
        },
        recovered: async data => {
          check(isDeepStrictEqual(delivered, await logs()), 'Retry changed an accepted set');
          const current = await compare(web, personal, JSON.parse(data), true);
          check(current.spaceCursor > last.spaceCursor && current.accountCursor > last.accountCursor, 'Recovery stalled');
          const stable = await compare(web, personal, JSON.parse(data), true);
          check(stable.spaceCursor === current.spaceCursor && stable.accountCursor === current.accountCursor,
            'Re-reading the accepted edits created new versions');
          console.log('Unsent edits returned to their original owner after remote sign-out', stable);
        },
        join: async () => {
          const joined = await web.evaluate(invite => window.workoutPeer.join(invite), client.invite);
          check(joined === client.id, 'Unexpected client space');
          const count = () => trainer.evaluate(id => window.workoutPeer.shared(id), joined);
          check(await count() === 0, 'Body entries were shared by default');
          await web.evaluate(id => window.workoutPeer.share(id, true), joined);
          check(await count() === 1, 'Explicit share missing');
          await web.evaluate(id => window.workoutPeer.share(id, false), joined);
          check(await count() === 0, 'Body entries still shared');
          console.log('Joined as client. Direct and role-restricted writes refused. Sharing off, on and off passed');
        },
        shared: async () => {
          const logs = await trainer.evaluate(id => window.workoutPeer.serverLogs(id), client.id);
          check(logs.length === 1 && logs[0]?.id === 'client-set', "The trainer did not get the client's set");
        },
        revoke: async () => {
          await trainer.evaluate(id => window.workoutPeer.revoke(id), client.id);
          const visible = await web.evaluate(id => window.workoutPeer.programs(id), client.id);
          const assigned = await trainer.evaluate(id => window.workoutPeer.programs(id), client.id);
          check(!visible.length && assigned.length === 1 && assigned[0] === 'assigned', 'Unexpected revoked space contents');
          check(await trainer.evaluate(id => window.workoutPeer.shared(id), client.id) === 0, 'Revoked membership still shares');
        },
        removed: async () => {
          const theirs = await trainer.evaluate(id => window.workoutPeer.serverLogs(id), client.id);
          const own = await web.evaluate(id => window.workoutPeer.serverLogs(id), personal);
          check(![...theirs, ...own].some(row => row.id === 'late-set'), 'A set logged after removal reached the server');
          check(!own.some(row => row.id === 'client-set'), 'A client set moved into the personal space');
        },
        complete: async () => {
          await web.evaluate(() => window.workoutPeer.checkLogout());
          console.log('Offline revocation and recovery after a lost global sign-out reply passed');
          second = await trainer.evaluate(() => window.workoutPeer.seedSecondAccount());
        },
        adopt: () => read(other),
        adopted: async () => {
          await trainer.evaluate(id => window.workoutPeer.checkSecondAccount(id), second);
          const assigned = await trainer.evaluate(id => window.workoutPeer.programs(id), client.id);
          check(assigned.length === 1 && assigned[0] === 'assigned', 'Local training leaked to the trainer space');
          console.log('A different account adopted only its own local training after an interrupted first download');
        },
        deleted: async () => {
          await trainer.evaluate(([own, shared]) => window.workoutPeer.checkDeleted(own, shared), [second, client.id] as const);
          console.log('The phone deleted its account through a lost reply. Another signed-in browser found nothing left');
          await trainer.evaluate(() => window.workoutPeer.signOut());
          await passwords;
          await reuse;
          console.log('A browser killed before saving a renewed session came back. One two renewals behind had to sign in, and sent its edit');
        },
        ...edgeCases({ stack, web, trainer, read, control, owner, other, personal }),
      });
      await trainer.evaluate(() => window.workoutPeer.signOut());
      await delay(Math.max(0, expires - Date.now()));
      await trainer.evaluate(([address, code]) => window.workoutPeer.rejectCode(address, code), [expired, oldCode] as const);
      console.log('Expired email code refused');
    });
  });
  console.log('Isolated Supabase integration passed');
}

try {
  await run();
} catch (error) {
  // Do not print exceptions from Playwright, Supabase or a child process:
  // these may contain credentials or request data.
  console.error(error instanceof TestFailure ? error.message : 'Isolated integration failed. See the last completed stage above.');
  process.exitCode = 1;
}
