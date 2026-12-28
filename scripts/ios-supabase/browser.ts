import { isDeepStrictEqual } from 'node:util';
import { resolve } from 'node:path';
import { chromium, type Browser, type Page } from '@playwright/test';
import { build } from 'vite';
import { localOrigin, repo, TestFailure, type LocalStack, type Scenario } from './stack.ts';

export function check(ok: unknown, reason: string): asserts ok {
  if (!ok) throw new TestFailure(reason); // No raw rows, credentials or browser messages in output.
}

export async function webBundle({ api, publicKey }: Pick<LocalStack, 'api' | 'publicKey'>, scenario: Scenario = 'workouts') {
  const goals = scenario === 'goals';
  const result = await build({
    root: repo, configFile: false, envDir: false, publicDir: false, logLevel: 'silent',
    resolve: { alias: goals ? [{ find: /^\.\/spaceProtocol$/, replacement: resolve(repo, 'src/sync/goal-draft/browser.ts') }] : [] },
    define: {
      'process.env.NODE_ENV': JSON.stringify('production'),
      'import.meta.env.VITE_SUPABASE_URL': JSON.stringify(localOrigin(api)),
      'import.meta.env.VITE_SUPABASE_ANON_KEY': JSON.stringify(publicKey),
    },
    build: {
      target: 'es2022', write: false,
      lib: { entry: resolve(repo, 'scripts/ios-supabase', goals ? 'goal-peer.tsx' : 'peer.ts'), formats: ['iife'], name: 'TestPeer' },
    },
  });
  const output = Array.isArray(result) ? result[0] : result;
  if (!output || !('output' in output)) throw new TestFailure('Missing test bundle');
  const chunks = output.output.filter(chunk => chunk.type === 'chunk');
  check(chunks.length === 1, 'Expected one browser test bundle');
  return chunks[0]!.code;
}

export async function openPeer(browser: Browser, api: string, script: string) {
  const context = await browser.newContext({ serviceWorkers: 'block' });
  const origin = localOrigin(api);
  const page = await context.newPage();
  // Give each peer its own origin storage without installing anything on
  // the web host. Only Auth and PostgREST can leave this browser context.
  const entry = origin + '/workout-test';
  await context.route('**/*', route => {
    const url = new URL(route.request().url());
    if (url.href === entry) return route.fulfill({ contentType: 'text/html', body: '<!doctype html><title>Workout test</title>' });
    if (url.origin === origin && /^\/(auth|rest)\/v1\//.test(url.pathname)) return route.continue();
    return route.abort();
  });
  await page.goto(entry);
  await page.addScriptTag({ content: script });
  check(await page.evaluate(() => Boolean(window.workoutPeer)), 'Browser peer did not load');
  return page;
}

export async function withPeers(stack: LocalStack, test: (owner: Page, trainer: Page) => Promise<void>, scenario: Scenario = 'workouts') {
  const script = await webBundle(stack, scenario);
  const browser = await chromium.launch();
  try {
    await test(await openPeer(browser, stack.api, script), await openPeer(browser, stack.api, script));
  } finally {
    await browser.close();
  }
}

export async function signIn(page: Page, email: string, nextCode: (to: string) => Promise<string>) {
  await page.evaluate(address => window.workoutPeer.send(address), email);
  const code = await nextCode(email);
  const wrong = code === '000000' ? '111111' : '000000';
  await page.evaluate(([address, digits]) => window.workoutPeer.rejectCode(address, digits), [email, wrong] as const);
  await page.evaluate(([address, digits]) => window.workoutPeer.verify(address, digits), [email, code] as const);
  return code;
}

export async function compare(owner: Page, space: string, phone?: unknown, recovered = false) {
  const { web, server, pending, refused } = await owner.evaluate(id => window.workoutPeer.snapshot(id), space);
  check(!pending && !refused, 'Web queue did not settle');
  check(isDeepStrictEqual(web, server), 'Web and server differ');
  const { programs, setLogs, workouts } = web.tables;
  const second = programs.at(-1);
  check(programs.length === (recovered ? 4 : 3) && second?.id === 'second' && programs[1]?.deletedAt === 10,
    'Unexpected row or tombstone count');
  if (phone !== undefined) {
    check(isDeepStrictEqual(phone, server), 'Swift and server differ');
    check(programs[0]?.name === (recovered ? 'Owner recovered' : 'Phone plan')
      && programs[0]?.updatedAt === (recovered ? 50 : 30), 'Phone winner missing');
    check(second.name === 'Later web edit' && second.updatedAt === 40, 'Web winner missing');
    check(web.settings.length === 1 && web.settings[0]?.countdown === (recovered ? 3 : 10), 'Private preference missing');
    if (recovered) {
      check(setLogs.length === 2 && setLogs[0]?.actualReps === 11 && setLogs[1]?.actualReps === 9
        && setLogs.every(log => log.done && !log.deletedAt && log.programId === 'one-offs'), 'Missing offline sets');
      check(workouts.length === 1 && workouts[0]?.dayId === 'local-day' && workouts[0].endedAt,
        'The finished workout did not survive recovery');
    }
  }
  return { spaceCursor: web.spaceCursor, accountCursor: web.accountCursor };
}
