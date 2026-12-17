import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { gzipSync } from 'node:zlib';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

// Every test signs in as its own user, so they can run side by side. The 3D sweep below is over a
// quarter of the suite and CPU-bound (software WebGL), so CI gives its @3d tests their own runners.
test.describe.configure({ mode: 'parallel' });

test('text how-tos are precached, while the 3D viewer stays lazy and works under the production CSP', () => {
  const assetsDir = join(process.cwd(), 'dist', 'assets');
  const files = readdirSync(assetsDir);
  const mainJs = files.find((f) => /^index-.*\.js$/.test(f));
  const howtosJs = files.find((f) => /^howtos-.*\.js$/.test(f));
  const viewer = files.find((f) => /^exerciseViewer-.*\.js$/.test(f));
  expect(mainJs).toBeTruthy();
  expect(howtosJs).toBeTruthy();
  expect(viewer).toBeTruthy();

  // The entry is ~202 kB gzip. Leave room for build variation without absorbing Three.js.
  const mainText = readFileSync(join(assetsDir, mainJs!), 'utf8');
  expect(gzipSync(mainText).length).toBeLessThanOrEqual(210_000);
  expect(mainText).not.toContain('elbows track inside your knees');
  expect(mainText).not.toContain('WebGLRenderer');
  const viewerText = readFileSync(join(assetsDir, viewer!), 'utf8');
  expect(viewerText).not.toContain('WebAssembly');
  expect(viewerText).not.toMatch(/\bnew\s+Worker\b/);

  // How-to chunk stays under the 600 KB raw budget and is precached by the service worker.
  expect(statSync(join(assetsDir, howtosJs!)).size).toBeLessThan(600_000);
  const sw = readFileSync(join(process.cwd(), 'dist', 'sw.js'), 'utf8');
  // Only the precache list controls installation. Activation cleanup may name current assets.
  const precache = sw.match(/precacheAndRoute\(\s*(\[[^\]]*\])/)?.[1];
  expect(precache).toContain(howtosJs!);
  expect(precache).not.toContain('exerciseViewer-');
  expect(precache).not.toContain('exercise-media/');
  const demoRoute = sw.split('.registerRoute(').slice(1)
    .find((route) => /cacheName:\s*["']exercise-3d-v1["']/.test(route));
  expect(demoRoute).toContain('CacheFirst');
  expect(demoRoute).toContain('exercise-media');
  expect(demoRoute).toContain('exerciseViewer-');
  expect(sw).toContain('exercise-clips-v1');
  expect(sw).toContain('RangeRequestsPlugin');

  const headers = readFileSync(join(process.cwd(), 'dist', '_headers'), 'utf8');
  const csp = headers.match(/Content-Security-Policy: (.+)/)?.[1]?.split(/;\s*/);
  expect(csp).toContain("media-src 'self'");
  expect(csp).toContain("worker-src 'self'");
  // Existing sign-in providers also appear in script-src.
  expect(csp?.find((directive) => directive.startsWith('script-src '))).toMatch(/^script-src 'self'(?: |$)/);
  expect(headers).not.toMatch(/'(?:wasm-)?unsafe-eval'/);
});

test('exercise how-tos: lazy in logger, works offline, fills cues in form, opens in swap sheet', async ({ context, page }) => {
  // Track network requests for the lazy howtos chunk and on-demand MP4 demos.
  const howtoChunkRequests: string[] = [];
  const mp4Requests: string[] = [];
  const viewerRequests: string[] = [];
  page.on('request', (req) => {
    if (/exerciseViewer-|\.glb$|\.track$/.test(req.url())) viewerRequests.push(req.url());
    if (/howtos-[^/]+\.js/i.test(req.url())) howtoChunkRequests.push(req.url());
    if (/\/exercise-media\/[^/]+\.mp4/i.test(req.url())) mp4Requests.push(req.url());
  });

  await signIn(page, uniqueEmail('howto'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');

  // Open a curated exercise in the logger: "how to" is closed, and logging a set works without opening it.
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  const toggle = page.getByRole('region', { name: 'how to' }).getByRole('button', { name: 'how to' });
  await expect(toggle).toBeVisible();
  await expect(toggle).toHaveAttribute('aria-expanded', 'false');
  expect(howtoChunkRequests).toHaveLength(0);

  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('button', { name: 'set 1' })).toContainText('✓');
  expect(howtoChunkRequests).toHaveLength(0);

  // Open "how to": chunk loads on demand and shows setup, steps, cues, mistakes, muscles, and demo link.
  await toggle.click();
  await expect(toggle).toHaveAttribute('aria-expanded', 'true');
  const howtoRegion = page.getByRole('region', { name: 'how to' });
  await expect(howtoRegion).toContainText('set up');
  await expect(howtoRegion).toContainText('do it');
  await expect(howtoRegion).toContainText('cues');
  await expect(howtoRegion).toContainText('mistakes');
  await expect(howtoRegion).toContainText('mainly quads, glutes');
  await expect(howtoRegion.getByRole('link', { name: /search for a demo/ })).toBeVisible();
  expect(howtoChunkRequests.length).toBeGreaterThanOrEqual(1);

  // Swap sheet: suggestion rows have a trailing "how to" button that swaps sheet content with "‹ back".
  await page.getByRole('button', { name: '↔ swap' }).click();
  const swapDialog = page.getByRole('dialog', { name: 'swap for today' });
  await expect(swapDialog).toBeVisible();
  const firstSwapHowTo = swapDialog.getByRole('button', { name: /^how to:/ }).first();
  await expect(firstSwapHowTo).toBeVisible();
  await firstSwapHowTo.click();
  const swapHowToDialog = page.getByRole('dialog', { name: /^how to ·/ });
  await expect(swapHowToDialog).toContainText('set up');
  await swapHowToDialog.getByRole('button', { name: '‹ back' }).click();
  await expect(page.getByRole('dialog', { name: 'swap for today' })).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('dialog', { name: 'swap for today' })).toHaveCount(0);

  // Exercise form: typing "goblet squat" shows "how to ›" and "use the how-to's cues" fills empty notes.
  await page.getByRole('banner').getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: '+ add exercise' }).click();
  const addSheet = page.getByRole('dialog', { name: 'add exercise' });
  await addSheet.getByLabel('name').fill('goblet squat');
  await expect(addSheet.getByRole('button', { name: 'how to ›' })).toBeVisible();
  const useCues = addSheet.getByRole('button', { name: "use the how-to's cues" });
  await expect(useCues).toBeVisible();
  await useCues.click();
  await expect(addSheet.getByLabel('notes')).toHaveValue(/elbows track inside your knees/);
  await expect(useCues).toHaveCount(0);
  await page.keyboard.press('Escape');
  await expect(addSheet).toHaveCount(0);

  // Exercise cold offline replay and the unseen-exercise fallback.
  await page.evaluate(async () => {
    if ('serviceWorker' in navigator) await navigator.serviceWorker.ready;
  });
  // No MP4 fetched during ordinary logging, picker search, or opening an exercise without tapping play.
  expect(mp4Requests).toHaveLength(0);

  // Open romanian deadlift online: play demo button appears, zero MP4 requests until tapped.
  await page.getByRole('button', { name: /romanian deadlift/ }).click();
  const rdlRegion = page.getByRole('region', { name: 'how to' });
  await rdlRegion.getByRole('button', { name: 'how to' }).click();
  await expect(rdlRegion).toContainText('mainly hamstrings, glutes');
  const playBtn = rdlRegion.getByRole('button', { name: /play demo · barbell/ });
  await expect(playBtn).toBeVisible();
  expect(mp4Requests).toHaveLength(0);

  expect(viewerRequests).toHaveLength(0);
  await playBtn.click();
  const canvas = rdlRegion.getByRole('img', { name: 'romanian deadlift (barbell) demo' });
  await expect(canvas).toBeVisible();
  await expect(rdlRegion).toContainText('saved offline');
  for (const part of ['exerciseViewer-', 'mannequin.', 'barbell.', 'romanian-deadlift.']) {
    expect(viewerRequests.some((url) => url.includes(part))).toBeTruthy();
  }
  expect(mp4Requests).toHaveLength(0);
  await expect(canvas).toHaveCSS('touch-action', 'pan-y');
  await canvas.scrollIntoViewIfNeeded();
  await rdlRegion.getByRole('button', { name: 'pause demo' }).click();
  const slider = rdlRegion.getByRole('slider', { name: 'demo position' });
  const paused = await slider.inputValue();
  await canvas.hover();
  await page.mouse.down();
  await page.mouse.move(42, 421, { steps: 5 });
  await page.mouse.up();
  await expect(rdlRegion.getByRole('button', { name: '3/4' })).toHaveAttribute('aria-pressed', 'false');
  await expect(slider).toHaveValue(paused);
  await rdlRegion.getByRole('button', { name: 'resume demo' }).click();
  await expect(slider).not.toHaveValue(paused);

  const loss = await canvas.evaluateHandle((el: HTMLCanvasElement) => el.getContext('webgl2')!.getExtension('WEBGL_lose_context')!);
  await loss.evaluate((ext) => ext.loseContext());
  await expect(rdlRegion.getByRole('status')).toContainText('restoring demo');
  await loss.evaluate((ext) => ext.restoreContext());
  await loss.dispose();
  await expect(rdlRegion.getByRole('status')).toHaveCount(0);
  const restored = await slider.inputValue();
  await expect(slider).not.toHaveValue(restored);

  const gl = await canvas.evaluateHandle((el: HTMLCanvasElement) => el.getContext('webgl2')!);
  await rdlRegion.getByRole('button', { name: 'how to' }).click();
  await expect(canvas).toHaveCount(0);
  await expect.poll(() => gl.evaluate((ctx) => ctx.isContextLost())).toBe(true);
  await gl.dispose();

  await context.setOffline(true);
  await page.reload();
  await expect(page.getByRole('heading', { name: 'romanian deadlift' })).toBeVisible();
  const rdlOffline = page.getByRole('region', { name: 'how to' });
  await rdlOffline.getByRole('button', { name: 'how to' }).click();
  await expect(rdlOffline).toContainText('mainly hamstrings, glutes');
  const offlinePlay = rdlOffline.getByRole('button', { name: /play demo · barbell/ });
  await expect(offlinePlay).toContainText('saved offline');
  await offlinePlay.click();
  await expect(canvas).toBeVisible();
  await expect(rdlOffline.getByRole('button', { name: 'pause demo' })).toBeVisible();

  // Unseen animated exercise offline ("bicep curl" via add-exercise picker): text still loads, demo says unavailable offline.
  await page.getByRole('banner').getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: '+ add exercise' }).click();
  const offlineAdd = page.getByRole('dialog', { name: 'add exercise' });
  await offlineAdd.getByLabel('name').fill('bicep curl');
  await offlineAdd.getByRole('button', { name: 'how to ›' }).click();
  const curlSheet = page.getByRole('dialog', { name: 'how to · bicep curl' });
  await expect(curlSheet).toContainText('mainly biceps');
  await curlSheet.getByRole('button', { name: /play demo · dumbbells/ }).click();
  await expect(curlSheet).toContainText('demo unavailable offline');
  await context.setOffline(false);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await curlSheet.getByRole('button', { name: 'retry' }).click();
  await expect(curlSheet.getByRole('img', { name: 'bicep curl (dumbbells) demo' })).toBeVisible();
  await expect(curlSheet.getByRole('button', { name: 'resume demo' })).toBeVisible();
});

test('a 3D-only exercise can retry and play without offering a missing video', async ({ page }) => {
  await page.route('**/assets/animations-*.js', (route) => route.fulfill({
    contentType: 'application/javascript',
    body: 'export default {format: "workout-guy/exercise-animations@1", clips: {}}',
  }));
  await page.route('**/exercise-media/*.track', (route) => route.abort(), { times: 1 });
  await signIn(page, uniqueEmail('track-only'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /romanian deadlift/ }).click();
  const region = page.getByRole('region', { name: 'how to' });
  await region.getByRole('button', { name: 'how to' }).click();
  await region.getByRole('button', { name: /play demo/ }).click();
  await expect(region.getByRole('status')).toContainText('couldn’t load 3D demo');
  await expect(region.getByRole('button', { name: 'use video' })).toHaveCount(0);
  await region.getByRole('button', { name: 'retry' }).click();
  await expect(region.getByRole('img', { name: 'romanian deadlift (barbell) demo' })).toBeVisible();
});

// Slider position (of 1000) for each demo's key pose: the deepest bend unless noted.
const keyPose: Record<string, number> = {
  'kettlebell swing': 480, // backswing, bell between the thighs
  'dead bug': 250, // one side fully extended
  plank: 1000, // the held position at the end of the setup
  'side plank': 1000,
  'hollow body hold': 1000,
  'russian twists': 250, // full turn
  'mountain climbers': 219, // knee tucked under the chest
  'high-plank shoulder taps': 250, // hand at the opposite shoulder
  burpees: 800, // jump
  'walking lunge': 280, // bottom of the first stride
  'step-up': 260, // driving up, trailing foot just off the floor
  'jump squats': 890, // top of the flight
  'dumbbell thrusters': 720, // overhead lockout
  'high knees': 167, // knee at hip height
  'jump rope': 0, // rope beneath the shoes
  treadmill: 375, // flight after push-off
  'stationary bike': 375, // crank between top and bottom
  'rowing machine': 333, // finish at the lower ribs
  'stair climber': 250, // passing the planted foot
  elliptical: 250, // longest stride
};
const rig = JSON.parse(readFileSync(join(process.cwd(), 'src', 'data', 'howtos', 'rig.json'), 'utf8')) as {
  demos: Record<string, unknown>;
};

// One login covers a group, so the sweep grows by whole tests instead of outgrowing one timeout.
// The ten pilot demos stay in a single session, to keep opening many viewers in a row covered.
const PILOT = 10;
const GROUP = 8;
const keys = Object.keys(rig.demos);
const groups = [keys.slice(0, PILOT)];
for (let i = PILOT; i < keys.length; i += GROUP) groups.push(keys.slice(i, i + GROUP));

for (const [index, group] of groups.entries()) {
  test(`3D demos render cleanly across angles and live themes, group ${index + 1}: ${group[0]} to ${group.at(-1)}`, { tag: '@3d' }, async ({ page }, info) => {
    test.setTimeout(120_000);
    let current = 'sign-in';
    const problems: string[] = [];
    page.on('console', (msg) => {
      if (msg.type() === 'error' && /shader|WebGLProgram/i.test(msg.text())) problems.push(`${current}: ${msg.text()}`);
    });
    page.on('pageerror', (error) => problems.push(`${current}: ${error.message}`));
    await page.emulateMedia({ reducedMotion: 'reduce' });
    await signIn(page, uniqueEmail('orbit'));
    await createFromTemplate(page);
    await startWorkout(page, 'strength a');
    for (const exercise of group) {
      current = exercise;
      await test.step(exercise, async () => {
        await page.getByRole('button', { name: '+ add exercise' }).click();
        const add = page.getByRole('dialog', { name: 'add exercise' });
        await expect(add).toBeVisible();
        await add.getByLabel('name').fill(exercise);
        await add.getByRole('button', { name: 'how to ›' }).click();
        const sheet = page.getByRole('dialog', { name: 'how to · ' + exercise });
        await sheet.getByRole('button', { name: /play demo/ }).click();
        const canvas = sheet.locator('canvas');
        await expect(canvas).toBeVisible();
        const player = canvas.locator('../..');
        await player.scrollIntoViewIfNeeded();
        await expect.poll(() => canvas.evaluate((el: HTMLCanvasElement) => el.width)).toBeGreaterThan(400);
        const slider = sheet.getByRole('slider', { name: 'demo position' });
        await slider.fill(String(keyPose[exercise] ?? 500));
        let previous: Buffer | undefined;
        for (const theme of ['midnight', 'paper']) {
          await page.evaluate((value) => {
            document.documentElement.dataset.theme = value;
            document.documentElement.dataset.scheme = value === 'paper' ? 'light' : 'dark';
          }, theme);
          for (const angle of ['front', '3/4', 'side', 'back']) {
            const pill = sheet.getByRole('button', { name: angle, exact: true });
            await pill.click();
            await expect(pill).toHaveAttribute('aria-pressed', 'true');
            const name = [exercise.replaceAll(' ', '-'), theme, angle.replace('/', '-')].join('-');
            await player.screenshot({ path: info.outputPath(name + '.png') });
            const shot = await canvas.screenshot();
            expect(shot.equals(previous ?? Buffer.alloc(0)), `${exercise} ${theme} ${angle}`).toBe(false);
            previous = shot;
          }
        }
        // Closing the sheet frees its context, so a long sweep never runs the browser out of them.
        const gl = await canvas.evaluateHandle((el: HTMLCanvasElement) => el.getContext('webgl2')!);
        await page.keyboard.press('Escape');
        await expect(sheet).toHaveCount(0);
        await expect.poll(() => gl.evaluate((ctx) => ctx.isContextLost()), `${exercise} viewer released`).toBe(true);
        await gl.dispose();
        expect(problems, exercise).toEqual([]);
      });
    }
  });
}
