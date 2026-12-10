/*
 * Measures what a person waits for: switching spaces, the clients overview, app start and the
 * heavier tabs, with synthetic data on a simulated mobile network. See perf/README.md.
 *
 *   node perf/run.ts [--browser chromium,webkit] [--cpu 1,2,4] [--net 4g,weak] [--reps 5] [--only switch,overview,start,tabs,log,halfway] [--no-build] [--out file]
 */
import { chromium, webkit, type BrowserContext, type Page } from '@playwright/test';
import { execFileSync, spawn, type ChildProcess } from 'node:child_process';
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { runnerImport } from 'vite';
import { BUSY, calm, watchOthers } from './load.ts';
import { Link, NETS, apiProxy, appProxy, type Logged } from './server.ts';

const ROOT = new URL('..', import.meta.url).pathname;
const OUT = `${ROOT}perf/.out`;
const PORTS = { supabase: 54381, api: 54382, preview: 4283, app: 4284 };
const API = `https://localhost:${PORTS.api}`;
const APP = `http://localhost:${PORTS.app}`;

const arg = (name: string, fallback: string) => {
  const i = process.argv.indexOf(`--${name}`);
  return i < 0 ? fallback : process.argv[i + 1]!;
};
const list = (name: string, fallback: string) => arg(name, fallback).split(',');
const browsers = list('browser', 'chromium');
const cpus = list('cpu', '2').map(Number);
const nets = list('net', '4g') as (keyof typeof NETS)[];
const reps = Number(arg('reps', '5'));
const only = list('only', 'switch,overview,start,tabs,log');
mkdirSync(OUT, { recursive: true });

// ---------- servers ----------

const children: ChildProcess[] = [];
const stop = () => children.forEach((c) => c.kill());
process.on('exit', stop);
process.on('SIGINT', () => process.exit(1));

async function up(url: string) {
  for (let i = 0; i < 300; i++) {
    if (await fetch(url).then((r) => r.ok, () => false)) return;
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`${url} didn't start`);
}

const env = { ...process.env, VITE_SUPABASE_URL: API, VITE_SUPABASE_ANON_KEY: 'fake-anon-key', VITE_CONTACT_EMAIL: 'privacy@example.test', VITE_GOOGLE_SIGN_IN: '', VITE_GOOGLE_CLIENT_ID: '' };
const vite = `${ROOT}node_modules/vite/bin/vite.js`;
if (!process.argv.includes('--no-build')) execFileSync('node', [vite, 'build', '--config', 'perf/vite.config.ts'], { cwd: ROOT, env, stdio: ['ignore', 'ignore', 'inherit'] });
for (const port of Object.values(PORTS)) {
  if (await fetch(`http://localhost:${port}`).then(() => true, (e: Error & { cause?: { code?: string } }) => e.cause?.code !== 'ECONNREFUSED')) throw new Error(`port ${port} is taken`);
}
children.push(spawn('node', ['e2e/fake-supabase.ts'], { cwd: ROOT, env: { ...env, FAKE_SUPABASE_PORT: String(PORTS.supabase) }, stdio: ['ignore', 'ignore', 'inherit'] }));
children.push(spawn('node', [vite, 'preview', '--config', 'perf/vite.config.ts', '--port', String(PORTS.preview), '--strictPort', '--bypass-lock'], { cwd: ROOT, env, stdio: ['ignore', 'ignore', 'inherit'] }));
const DIRECT = `http://localhost:${PORTS.supabase}`;
await up(`${DIRECT}/health`);
await up(`http://localhost:${PORTS.preview}`);
const link = new Link();
await apiProxy(link, DIRECT, PORTS.api, OUT);
await appProxy(link, `http://localhost:${PORTS.preview}`, PORTS.app);

// ---------- data ----------

interface Session {
  access_token: string;
  user: { id: string };
}
async function call(path: string, body: unknown, s?: Session) {
  const r = await fetch(`${DIRECT}${path}`, { method: 'POST', headers: { 'content-type': 'application/json', ...(s ? { authorization: `Bearer ${s.access_token}` } : {}) }, body: JSON.stringify(body) });
  const out = (await r.json()) as unknown;
  if (!r.ok) throw new Error(`${path}: ${JSON.stringify(out)}`);
  return out;
}
async function account(email: string, type: 'trainer' | 'individual'): Promise<Session> {
  await call('/auth/v1/otp', { email });
  const s = (await call('/auth/v1/verify', { email, token: '123456', type: 'email' })) as Session;
  await call('/rest/v1/rpc/set_account_type', { p_type: type }, s);
  return s;
}
interface Space {
  id: string;
  name: string;
  invite_code: string;
}
type Seed = typeof import('./seed.ts');
const seed = (await runnerImport<Seed>(`${ROOT}perf/seed.ts`, { configFile: false, logLevel: 'error' })).module;

async function pushAll(space: string, rows: { kind: string; data: { id: string; updatedAt: number } }[], s: Session) {
  for (let i = 0; i < rows.length; i += 400) {
    const back = (await call('/rest/v1/rpc/push_records', { p_space: space, p_rows: rows.slice(i, i + 400).map((r) => ({ kind: r.kind, id: r.data.id, data: r.data, updated_at: r.data.updatedAt })) }, s)) as { refused: string | null }[];
    if (back.length) throw new Error(`server changed or refused ${back.length} rows: ${JSON.stringify(back[0]).slice(0, 300)}`);
  }
}

const NOW = Date.now();
const trainer = await account('coach@example.test', 'trainer');
const create = async (name: string, personal: boolean) => [(await call('/rest/v1/rpc/create_space', { p_name: name, p_personal: personal }, trainer)) as Space | Space[]].flat()[0]!;
const mine = await create('my programs', true);
const library = seed.spaceRows('library', 999, { blocks: [6, 6, 8, 8], into: 1, days: 4, exercises: 6 }, NOW);
await pushAll(mine.id, [...library.structure, ...library.training], trainer);
const sizes: Record<string, number> = {};
const name = (c: number) => `client ${String(c).padStart(2, '0')}`;
for (let c = 1; c <= seed.CLIENTS; c++) {
  const space = await create(name(c), false);
  const client = await account(`client-${c}@example.test`, 'individual');
  await call('/rest/v1/rpc/join_space', { p_code: space.invite_code }, client);
  const { structure, training } = seed.spaceRows(name(c), c, seed.shapeOf(c), NOW);
  await pushAll(space.id, structure, trainer);
  await pushAll(space.id, training, client);
  sizes[name(c)] = structure.length + training.length;
  if (c % 3) {
    await call('/rest/v1/rpc/push_account_records', { p_rows: seed.checkIns(NOW).map((x) => ({ kind: 'checkIns', id: x.id, data: x, updated_at: x.updatedAt })) }, client);
    await call('/rest/v1/rpc/set_check_in_share', { p_space: space.id, p_on: true }, client);
  }
}
console.log('records per space:', JSON.stringify(sizes), `· my programs: ${library.structure.length + library.training.length}`);

// ---------- one measurement ----------

interface Span {
  start: number;
  end: number;
}
interface Probe {
  net: (Span & { url: string; method: string; chars?: number })[];
  tx: (Span & { mode: string; stores: string })[];
  long: Span[];
  taps: number[];
  screens: { t: number; text: string }[];
  ops: number;
  measures: (Span & { name: string })[];
  now: number;
}

export interface Result {
  scenario: string;
  browser: string;
  cpu: number;
  net: string;
  rep: number;
  /** Tap (or launch) to the final content. */
  total: number;
  /** Tap until the app itself is finished (a switch: its sheet closes, the toast shows). */
  done?: number;
  /** To the first content that isn't the old screen. */
  first: number;
  /** Where `total` went. They add up to it. */
  split: { network: number; write: number; compute: number; render: number };
  /** Named spans inside `total`: time covered, calls. */
  spans: Record<string, { ms: number; n: number }>;
  requests: number;
  preflights: number;
  kb: number;
  rawKb: number;
  server: number;
  transfer: number;
  txWrite: number;
  txRead: number;
  ops: number;
  longest: number;
  /** When the screen changed, ms after the tap, with how it began. */
  screens: [number, string][];
  timeline: [number, number, string][];
  /** Cores used by other work on this machine meanwhile. */
  others?: number;
  /** A switch: goals worked out again after the pull, one program at a time. */
  regenerate?: { ms: number; n: number };
}

const read = (page: Page) =>
  page.evaluate(() => {
    const p = (window as unknown as { __perf: object }).__perf;
    return { ...p, measures: performance.getEntriesByType('measure').filter((m) => m.name.startsWith('app:')).map((m) => ({ name: m.name.slice(4), start: m.startTime, end: m.startTime + m.duration })), now: performance.now() } as unknown as Probe;
  });
const reset = async (page: Page) => {
  link.log = [];
  await page.evaluate(() => {
    const p = (window as unknown as { __perf: Probe }).__perf;
    Object.assign(p, { net: [], tx: [], long: [], taps: [], screens: p.screens.slice(-1), ops: 0 });
    performance.clearMeasures();
  });
};

/** Length of the union of some spans, within [from, to]. */
function covered(spans: Span[], from: number, to: number): number {
  const s = spans.map((x) => [Math.max(x.start, from), Math.min(x.end || to, to)] as const).filter(([a, b]) => b > a).sort((a, b) => a[0] - b[0]);
  let total = 0;
  let at = from;
  for (const [a, b] of s) {
    if (b <= at) continue;
    total += b - Math.max(a, at);
    at = b;
  }
  return total;
}

/**
 * Every moment goes to one thing, in this order: a request is out; regenerate is running
 * (compute); a write transaction is open; a read transaction or one of the app's timed functions
 * is running (compute); else it's rendering (React, layout, paint) and idle gaps between frames.
 * `background`: the screen doesn't wait for requests (a tab, app start), so they come last instead.
 */
function split(p: Probe, from: number, to: number, background: boolean) {
  const net = background ? [] : p.net;
  const regen = p.measures.filter((m) => m.name === 'regenerate');
  const write = p.tx.filter((t) => t.mode === 'readwrite');
  const readers = [...p.tx.filter((t) => t.mode === 'readonly'), ...p.measures.filter((m) => !['run', 'switchSpace', 'clientOverview', 'refreshLibrary', 'pull', 'push', 'clearSpace', 'regenerate', 'ProgressScreen', 'Today', 'CalendarScreen'].includes(m.name))];
  const a = covered(net, from, to);
  const b = covered([...net, ...regen], from, to);
  const c = covered([...net, ...regen, ...write], from, to);
  const d = covered([...net, ...regen, ...write, ...readers], from, to);
  const e = covered([...net, ...regen, ...write, ...readers, ...p.net], from, to);
  return { network: a + (e - d), compute: b - a + (d - c), write: c - b, render: to - from - e };
}

function result(scenario: string, where: { browser: string; cpu: number; net: string; rep: number }, p: Probe, log: Logged[], from: number, isNew?: (text: string) => boolean): Result {
  const after = p.screens.filter((s) => s.t >= from);
  const final = p.screens.at(-1)!;
  const to = Math.max(final.t, from);
  const fresh = after.find((s) => (isNew ? isNew(s.text) : true)) ?? final;
  const within = <T extends Span>(xs: T[]) => xs.filter((x) => x.start < to && (x.end || to) > from);
  const spans: Result['spans'] = {};
  for (const n of new Set(p.measures.map((m) => m.name))) {
    const some = within(p.measures.filter((m) => m.name === n));
    if (some.length) spans[n] = { ms: Math.round(covered(some, from, to)), n: some.length };
  }
  const inTime = within(p.net).length;
  const api = log.filter((l) => /\/(rest|auth)\//.test(l.path));
  const calls = api.filter((l) => l.method !== 'OPTIONS').slice(0, inTime);
  return {
    scenario, ...where,
    total: to - from,
    first: fresh.t - from,
    split: split(p, from, to, / tab |^app start|^log/.test(scenario)),
    spans,
    requests: inTime,
    preflights: api.filter((l) => l.method === 'OPTIONS' && l.at <= (calls.at(-1)?.at ?? Infinity)).length,
    kb: calls.reduce((n, l) => n + l.bytes, 0) / 1024,
    rawKb: calls.reduce((n, l) => n + l.raw, 0) / 1024,
    server: calls.reduce((n, l) => n + l.server, 0),
    transfer: calls.reduce((n, l) => n + l.transfer, 0),
    txWrite: within(p.tx.filter((t) => t.mode === 'readwrite')).length,
    txRead: within(p.tx.filter((t) => t.mode === 'readonly')).length,
    ops: p.ops,
    longest: Math.max(0, ...within(p.long).map((l) => l.end - l.start)),
    screens: after.map((s) => [Math.round(s.t - from), s.text.slice(0, 140)]),
    timeline: [...within(p.net).map((n): [number, number, string] => [Math.round(n.start - from), Math.round(n.end - from), `${n.method} ${n.url.replace(API, '').replace(/select=[^&]*&/, '').slice(0, 110)}`]), ...within(p.measures.filter((m) => ['clearSpace', 'regenerate', 'pull', 'run', 'push', 'refreshLibrary'].includes(m.name))).map((m): [number, number, string] => [Math.round(m.start - from), Math.round(m.end - from), m.name])].sort((a, b) => a[0] - b[0]),
  };
}

// ---------- the phone ----------

const PHONE = { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, deviceScaleFactor: 3, colorScheme: 'dark', ignoreHTTPSErrors: true } as const;
const probe = readFileSync(new URL('./probe.js', import.meta.url), 'utf8');

/** A profile on disk: a private one would keep IndexedDB in memory. */
async function phone(browser: string): Promise<BrowserContext> {
  const dir = `${OUT}/profile-${browser}`;
  rmSync(dir, { recursive: true, force: true });
  const type = browser === 'webkit' ? webkit : chromium;
  const c = await type.launchPersistentContext(dir, { ...PHONE, headless: true, ...(browser === 'webkit' && process.env['PERF_WEBKIT'] ? { executablePath: process.env['PERF_WEBKIT'] } : {}) });
  await c.addInitScript({ content: probe });
  const page = c.pages()[0] ?? (await c.newPage());
  link.net = NETS.none;
  await page.goto(`${APP}/privacy.html`);
  await page.evaluate((s) => localStorage.setItem('sb-localhost-auth-token', JSON.stringify(s)), trainer);
  await page.goto(APP);
  await synced(page);
  // Until the service worker has the app saved, a launch isn't a home-screen launch.
  await page.evaluate(() => navigator.serviceWorker?.ready.then(() => undefined));
  await page.reload();
  await synced(page);
  return c;
}
const synced = (page: Page) => page.getByRole('button', { name: 'sync: synced' }).waitFor({ timeout: 120_000 });
const quiet = async (page: Page, ms = 600) => {
  for (;;) {
    const left = await page.evaluate((ms) => {
      const p = (window as unknown as { __perf: Probe }).__perf;
      const last = Math.max(0, p.screens.at(-1)?.t ?? 0, p.taps.at(-1) ?? 0, ...p.net.map((n) => n.end || Infinity), ...p.tx.map((t) => t.end || performance.now()));
      return last + ms - performance.now();
    }, ms);
    if (left <= 0) return;
    await page.waitForTimeout(Math.min(Math.max(left, 20), 200));
  }
};
async function throttle(page: Page, browser: string, rate: number) {
  if (browser !== 'chromium') return;
  const s = await page.context().newCDPSession(page);
  await s.send('Emulation.setCPUThrottlingRate', { rate });
}

const tab = (page: Page, n: string) => page.getByRole('navigation').getByRole('button', { name: n, exact: true });

async function openSheet(page: Page) {
  await page.getByRole('button', { name: /^showing .*switch$/ }).click();
  await page.getByRole('dialog', { name: 'switch' }).waitFor();
}
const shown = async (page: Page) => ((await page.getByRole('button', { name: /^showing .*switch$/ }).getAttribute('aria-label')) ?? '').replace(/^showing /, '').replace(/( \(client\))?\. switch$/, '');
/** Waits out a switch: the runner is done and the screen has settled. */
async function switched(page: Page, to: string) {
  await page.getByRole('button', { name: new RegExp(`^showing ${to}`) }).waitFor({ timeout: 180_000 });
  await page.waitForFunction(() => performance.getEntriesByName('app:switchSpace').length > 0, undefined, { timeout: 180_000 });
  await quiet(page);
}

const results: Result[] = [];
/** Runs a trial, again (up to three times) if other work on this machine got in its way. */
async function trial(run: () => Promise<Result>): Promise<void> {
  for (let i = 1; ; i++) {
    await calm();
    const others = watchOthers();
    const r = await run();
    const cores = others();
    if (cores < BUSY || i === 3) return keep({ ...r, others: Math.round(cores * 100) / 100 });
    console.log(`(again: other work used ${cores.toFixed(1)} cores)`);
  }
}
const keep = (r: Result) => {
  results.push(r);
  const s = r.split;
  console.log(`${r.browser} cpu×${r.cpu} ${r.net} · ${r.scenario} #${r.rep}: ${Math.round(r.total)} ms (first ${Math.round(r.first)}${r.done ? `, done ${Math.round(r.done)}` : ''}) = net ${Math.round(s.network)} + write ${Math.round(s.write)} + compute ${Math.round(s.compute)} + render ${Math.round(s.render)} · ${r.requests} req +${r.preflights} pre, ${Math.round(r.kb)} KB`);
  writeFileSync(arg('out', `${OUT}/results.json`), JSON.stringify(results, null, 1));
};

for (const browser of browsers) {
  for (const cpu of browser === 'webkit' ? [1] : cpus) {
    for (const net of nets) {
      const at = (rep: number) => ({ browser, cpu, net, rep });
      const c = await phone(browser);
      const page = c.pages()[0]!;
      const errors: string[] = [];
      page.on('console', (m) => m.type() === 'error' && errors.push(m.text()));
      page.on('pageerror', (e) => errors.push(String(e)));
      link.net = NETS[net];
      await throttle(page, browser, cpu);

      const go = async (to: string, label = to) => {
        await tab(page, 'workout').click();
        await quiet(page);
        await openSheet(page);
        await quiet(page, 200);
        await reset(page);
        await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: new RegExp(`^${to}`) }).click();
        await switched(page, label);
        return read(page);
      };

      if (only.includes('switch')) {
        // To and fro between clients of each size. A trip back to one just seen is the same trip.
        const trips: [string, string][] = [['small', name(1)], ['typical', name(4)], ['typical', name(5)], ['typical, back again', name(4)], ['a year', name(14)]];
        for (let rep = 1; rep <= reps; rep++) {
          for (const [size, to] of trips) {
            await trial(async () => {
              if ((await shown(page)) === to) await go('my programs');
              const p = await go(to);
              const r = result(`switch · ${size}`, at(rep), p, link.log, p.taps[0]!, (t) => t.includes(`${to} block`));
            const regen = p.measures.filter((m) => m.name === 'regenerate');
              return { ...r, done: p.measures.find((m) => m.name === 'switchSpace')!.end - p.taps[0]!, regenerate: { ms: regen.reduce((n, m) => n + m.end - m.start, 0), n: regen.length } };
            });
          }
        }
      }
      if (only.includes('halfway')) {
        // Can the half-loaded screen be used? Taps into it while the new space is still coming down.
        await openSheet(page);
        await reset(page);
        await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: new RegExp(`^${name(14)}`) }).click();
        await page.getByText(`${name(14)} block 7`).waitFor();
        const covered = await page.getByRole('dialog', { name: 'switch' }).count();
        await page.getByRole('button', { name: 'program options' }).click();
        await page.getByRole('button', { name: /edit/ }).first().click();
        await page.waitForTimeout(700);
        const loading = await page.evaluate(() => performance.getEntriesByName('app:switchSpace').length === 0);
        await page.screenshot({ path: `${OUT}/halfway-${browser}.png` });
        console.log(`halfway: switch sheet still covering the screen: ${covered > 0}; in the editor at ${await page.evaluate(() => location.hash)} while still loading: ${loading}`);
        await page.waitForFunction(() => performance.getEntriesByName('app:switchSpace').length > 0, undefined, { timeout: 180_000 });
        await tab(page, 'workout').click();
        await quiet(page);
      }
      if (only.includes('overview')) {
        if ((await shown(page)) !== 'my programs') await go('my programs');
        for (let rep = 1; rep <= reps; rep++) {
          await trial(async () => {
          await openSheet(page);
          await quiet(page, 200);
          await reset(page);
          await page.getByRole('button', { name: /all at a glance/ }).click();
          await page.getByRole('list', { name: 'clients' }).waitFor({ timeout: 120_000 });
          await quiet(page);
          const p = await read(page);
          const r = result('clients overview', at(rep), p, link.log, p.taps[0]!, (t) => t.includes('client 01'));
          await tab(page, 'workout').click();
          await quiet(page);
          return r;
          });
        }
      }
      if (only.includes('tabs')) {
        for (const [size, to] of [['typical', name(7)], ['a year', name(14)]] as const) {
          await go(to);
          for (let rep = 1; rep <= reps; rep++) {
            for (const t of ['progress', 'calendar', 'workout']) {
              await trial(async () => {
                await tab(page, t === 'workout' ? 'calendar' : 'workout').click();
                await quiet(page);
                await reset(page);
                await tab(page, t).click();
                await quiet(page);
                const p = await read(page);
                return result(`${t} tab · ${size}`, at(rep), p, link.log, p.taps[0]!);
              });
            }
          }
        }
      }
      if (only.includes('start')) {
        for (const [size, to] of [['typical', name(7)], ['a year', name(14)]] as const) {
          await go(to);
          for (let rep = 1; rep <= reps; rep++) {
            await trial(async () => {
            link.log = [];
            const fresh = await c.newPage();
            await throttle(fresh, browser, cpu);
            await fresh.goto(APP);
            await synced(fresh);
            await quiet(fresh);
            const p = await read(fresh);
            const nav = await fresh.evaluate(() => {
              const n = performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming;
              return { html: n.responseEnd, dcl: n.domContentLoadedEventEnd, fp: performance.getEntriesByType('paint').map((x) => [x.name, x.startTime]), js: performance.getEntriesByType('resource').filter((r) => /\.js$/.test(r.name)).map((r) => [r.name.replace(/.*\//, ''), Math.round(r.startTime), Math.round((r as PerformanceResourceTiming).responseEnd)]) };
            });
            const r = result(`app start · ${size}`, at(rep), p, link.log, 0, (t) => t.includes('block'));
            await fresh.close();
            return Object.assign(r, { nav, syncedAt: Math.max(...p.measures.filter((m) => m.name === 'run').map((m) => m.end)) });
            });
          }
        }
      }
      if (only.includes('log')) {
        for (const [size, to] of [['typical', name(7)], ['a year', name(14)]] as const) {
          await go(to);
          await page.getByRole('list', { name: /^week \d+ workouts$/ }).getByRole('button').first().click();
          await page.getByRole('button', { name: '▶ start workout' }).click();
          await page.locator('main ul li button').first().click();
          const done = page.getByRole('button', { name: '✓ set complete' });
          for (let rep = 1; rep <= Math.min(reps, 3); rep++) {
            await done.waitFor();
            await quiet(page, 3000);
            await trial(async () => {
              await reset(page);
              await done.click();
              await quiet(page, 400);
              const p = await read(page);
              return result(`log a set · ${size}`, at(rep), { ...p, net: [] }, [], p.taps[0]!);
            });
          }
          await tab(page, 'workout').click();
          await page.getByRole('button', { name: 'discard workout' }).click();
          await quiet(page, 4000);
        }
      }
      if (errors.length) console.log('errors in the page:', [...new Set(errors)].slice(0, 5));
      await c.close();
    }
  }
}
stop();
process.exit(0);
