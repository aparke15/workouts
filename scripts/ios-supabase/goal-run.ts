// Only the local CLI runner has an entry point for the draft schema.
// Both clients see the same database via Auth and PostgREST.
import { randomUUID } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import { isDeepStrictEqual } from 'node:util';
import { check, signIn, withPeers } from './browser.ts';
import { prepareGoals } from './goal-scenario.ts';
import { runPhone } from './phone.ts';
import { inbox, TestFailure, withStack } from './stack.ts';

const synthetic = () => randomUUID() + '@example.invalid';

async function run() {
  const simulator = process.argv[2];
  check(process.argv.length <= 3 && (!simulator || /^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/.test(simulator)),
    'Expected a temporary simulator identifier from the verification runner');
  check(process.platform === 'darwin' && process.arch === 'arm64',
    'Run the native Supabase and Swift test on an Apple silicon Mac');
  await withStack(async (stack, scratch) => {
    const owner = synthetic(), other = synthetic();
    const read = inbox(stack.mail);
    await withPeers(stack, async (web, outsider) => {
      await signIn(web, owner, read);
      const nextCode = Date.now() + 1_100;
      await signIn(outsider, other, read);
      const goals = await prepareGoals(web, outsider, stack);
      await delay(Math.max(0, nextCode - Date.now()));
      let committed = goals.initial;
      let final = goals.initial;
      await runPhone(stack, scratch, simulator, owner, other, {
        code: () => read(owner),
        loaded: async state => {
          await goals.compare(60, state);
          return goals.slot;
        },
        competing: async () => {
          await goals.change(80);
          await goals.compare(80);
        },
        paused: async () => {
          await goals.compare(80);
          console.log('Older iPhone paused with its pending edit intact');
        },
        stale: async () => {
          await goals.change(85);
          await goals.compare(85);
        },
        rejected: async () => {
          await goals.compare(85);
          console.log('Stale iPhone decision rejected. The replacement comparison shows both current values');
        },
        delivered: async () => {
          committed = await goals.compare(70);
          check(committed.manual > goals.initial.manual, 'Missing phone decision');
        },
        recovered: async state => {
          check(isDeepStrictEqual(await goals.compare(70, state), committed), 'Retry wrote an accepted choice again');
          console.log('Verified iPhone recovery after losing the acknowledgement without an extra revision');
          await goals.legacy();
        },
        cleared: async () => {
          await delay(1_100);
          await goals.switchAccounts(first => signIn(web, first ? owner : other, read));
          final = await goals.reviewClear();
          check(final.manual > committed.manual, 'Explicit clear did not advance');
        },
        complete: async state => {
          check(isDeepStrictEqual(await goals.compare(null, state), final), 'Final state changed on reread');
          await delay(1_100);
          final = await goals.keepBoth(page => signIn(page, owner, read));
        },
        copied: async state => {
          check(isDeepStrictEqual(await goals.compare(null, state), final), 'Copy did not settle on both clients');
          console.log('All nine tables, the training log, settings and both cursors matched. No unsent or refused edits');
        },
      }, 'goals');
    }, 'goals');
  }, 'goals');
  console.log('Isolated Supabase goal verification passed');
}

try {
  await run();
} catch (error) {
  // Provider, browser and subprocess errors may include session details.
  console.error(error instanceof TestFailure ? error.message : 'Isolated goal verification failed. See the last completed stage.');
  process.exitCode = 1;
}
