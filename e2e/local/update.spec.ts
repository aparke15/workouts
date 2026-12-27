import { cpSync, existsSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, type Server } from 'node:http';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { extname, join } from 'node:path';
import { expect, test, type Page } from '@playwright/test';
import { createFromTemplate, startWorkout } from '../helpers';
import rig from '../../src/data/howtos/rig.json' with { type: 'json' };

/*
 * Updating the installed app. The build is served the way Cloudflare Pages does it, then replaced by
 * a "new version": the same build with its main script renamed, as a change to it would.
 */

const TYPES: Record<string, string> = { '.js': 'application/javascript', '.css': 'text/css', '.html': 'text/html', '.svg': 'image/svg+xml', '.png': 'image/png', '.webmanifest': 'application/manifest+json' };

let root: string;
let server: Server;
let url: string;
/** The folder being served, and whether its main script hasn't arrived yet. */
let site: string;
let late: boolean;

const mainScript = (dir: string) => /src="\/(assets\/index-[^"]+\.js)"/.exec(readFileSync(join(dir, 'index.html'), 'utf8'))![1]!;

test.beforeEach(async () => {
  root = mkdtempSync(join(tmpdir(), 'update-'));
  const [v1, v2] = [join(root, 'v1'), join(root, 'v2')];
  for (const v of [v1, v2]) cpSync('dist-local', v, { recursive: true });
  const old = mainScript(v2).split('/')[1]!;
  renameSync(join(v2, 'assets', old), join(v2, 'assets', 'index-version2.js'));
  for (const f of ['index.html', 'sw.js', ...readdirSync(join(v2, 'assets')).map((a) => `assets/${a}`)]) {
    if (/\.(js|html)$/.test(f)) writeFileSync(join(v2, f), readFileSync(join(v2, f), 'utf8').replaceAll(old, 'index-version2.js'));
  }
  updateRevision(v2);
  [site, late] = [v1, false];

  server = createServer((req, res) => {
    const path = new URL(req.url!, 'http://x').pathname;
    if (path === '/index.html') return void res.writeHead(308, { location: '/' }).end();
    let file = join(site, path === '/' ? 'index.html' : path);
    let status = 200;
    if (!existsSync(file) || (late && path === `/${mainScript(site)}`)) {
      // Pages answers with the home page, as if it were found, unless the site has a 404 page.
      const notFound = join(site, '404.html');
      [file, status] = existsSync(notFound) ? [notFound, 404] : [join(site, 'index.html'), 200];
    }
    res.writeHead(status, { 'content-type': TYPES[extname(file)] ?? 'text/plain', 'x-content-type-options': 'nosniff' }).end(readFileSync(file));
  });
  await new Promise<void>((done) => server.listen(0, done));
  url = `http://localhost:${(server.address() as AddressInfo).port}/`;
});

// index.html changed, so its revision in the service worker does too.
function updateRevision(dir: string) {
  const worker = join(dir, 'sw.js');
  writeFileSync(worker, readFileSync(worker, 'utf8').replace(/url:"index\.html",revision:"[^"]+"/, 'url:"index.html",revision:"version2"'));
}

test.afterEach(() => {
  server.closeAllConnections();
  server.close();
  rmSync(root, { recursive: true, force: true });
});

const started = (page: Page) => expect(page.getByRole('button', { name: 'progress', exact: true })).toBeVisible();
/** Installed, and opened again so the saved copy is what runs. */
async function install(page: Page) {
  await page.goto(url);
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  await started(page);
}
/** Looks for a new version, and waits until it's ready or has failed to install. */
const checkForUpdate = (page: Page) =>
  page.evaluate(async () => {
    const reg = (await navigator.serviceWorker.getRegistration())!;
    await reg.update().catch(() => undefined);
    const sw = reg.installing;
    if (sw) await new Promise<void>((done) => sw.addEventListener('statechange', () => done()));
    return Boolean(reg.waiting);
  });
const running = (page: Page) => page.evaluate(() => document.querySelector<HTMLScriptElement>('script[type="module"]')!.src);

test('an update with a file that has not arrived yet waits; once it has, reload starts the new version', async ({ page, context }) => {
  await install(page);
  site = join(root, 'v2');
  late = true;
  expect(await checkForUpdate(page)).toBe(false);
  const again = await context.newPage();
  await page.close();
  await again.goto(url);
  await started(again);
  expect(await running(again)).not.toContain('version2');

  late = false;
  expect(await checkForUpdate(again)).toBe(true);
  await again.getByRole('button', { name: 'reload' }).click();
  await expect.poll(() => running(again).catch(() => '')).toContain('version2');
  await started(again);
});

test('a saved demo plays offline across an update with unchanged web code', async ({ page, context }) => {
  // To compare two real builds, point E2E_UPDATE_FROM at the older build without sync.
  // Otherwise exercise the same offline activation with an HTML-only update.
  site = process.env['E2E_UPDATE_FROM'] || 'dist-local';
  await install(page);
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /romanian deadlift/ }).click();

  const guide = page.getByRole('region', { name: 'how to' });
  const play = async () => {
    await guide.getByRole('button', { name: 'how to' }).click();
    await guide.getByRole('button', { name: /play demo · barbell/ }).click();
    await expect(guide.getByRole('img', { name: 'romanian deadlift (barbell) demo' })).toBeVisible();
    await expect(guide.getByRole('button', { name: 'pause demo' })).toBeVisible();
    await expect(guide).toContainText('saved offline');
  };
  await play();
  await context.setOffline(true);
  await page.reload();
  await play();

  // Force a real worker activation even when the two builds are byte-identical.
  const next = join(root, 'v1');
  const html = join(next, 'index.html');
  writeFileSync(html, readFileSync(html, 'utf8').replace('<head>', '<head><meta name="demo-update">'));
  updateRevision(next);
  site = next;
  await context.setOffline(false);
  expect(await checkForUpdate(page)).toBe(true);
  const reload = page.getByRole('button', { name: 'reload' });
  await expect(reload).toBeVisible();
  await context.setOffline(true);
  await reload.click();
  await expect(page.locator('meta[name="demo-update"]')).toHaveCount(1);
  await play();
  await page.reload();
  await play();
});

test('only activation retires obsolete 3D demos, even when reloading offline', async ({ page, context }) => {
  await install(page);
  const assets = readdirSync(join(root, 'v2', 'assets'));
  const viewer = assets.find((f) => /^exerciseViewer-.*\.js$/.test(f));
  const player = assets.find((f) => /^exerciseAnimation-.*\.js$/.test(f));
  expect(viewer).toBeTruthy();
  expect(player).toBeTruthy();
  const media = new Set([
    rig.mannequin,
    ...Object.values(rig.props).map(({ file }) => file),
    ...Object.values(rig.demos).map(({ track }) => track),
  ]);
  const current = [`/assets/${viewer}`, `/assets/${player}?viewer`, ...Array.from(media, (file) => '/exercise-media/' + file)];
  const previous = [
    '/assets/exerciseViewer-old.js', '/assets/exerciseAnimation-old.js?viewer',
    '/exercise-media/mannequin.0123456789abcdef.glb', '/exercise-media/barbell.0123456789abcdef.glb',
    '/exercise-media/romanian-deadlift.0123456789abcdef.track',
  ];
  const all = [...current, ...previous];
  await page.evaluate(async (paths) => {
    const cache = await caches.open('exercise-3d-v1');
    for (const path of paths) await cache.put(path, new Response(path));
  }, all);
  const cached = () => page.evaluate(async () => {
    const cache = await caches.open('exercise-3d-v1');
    return (await cache.keys()).map((req) => req.url.slice(location.origin.length)).sort();
  });

  site = join(root, 'v2');
  expect(await checkForUpdate(page)).toBe(true);
  const reload = page.getByRole('button', { name: 'reload' });
  await expect(reload).toBeVisible();
  expect(await cached()).toEqual(all.sort());
  await context.setOffline(true);
  await reload.click();
  await expect.poll(() => running(page).catch(() => '')).toContain('version2');
  await started(page);
  expect(await cached()).toEqual(current.sort());
});

test('an app whose saved copy is broken says so, and repairs itself without losing what is on the phone', async ({ page }) => {
  await install(page);
  await page.evaluate(async () => {
    localStorage.setItem('kept', 'yes');
    for (const name of await caches.keys()) {
      const cache = await caches.open(name);
      for (const req of await cache.keys()) if (/assets\/index-.*\.js/.test(req.url)) await cache.put(req, new Response('<!doctype html>', { headers: { 'content-type': 'text/html' } }));
    }
  });
  await page.reload();
  await expect(page.getByText("workout guy didn't start")).toBeVisible();
  await page.getByRole('button', { name: 'repair' }).click();
  await started(page);
  expect(await page.evaluate(() => localStorage.getItem('kept'))).toBe('yes');
});
