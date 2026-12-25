import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { gzipSync } from 'node:zlib';
import type { Locator, Page } from '@playwright/test';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

// Each test has its own user. CI gives the CPU-bound @3d sweep its own runners.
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
  await addSheet.getByRole('button', { name: 'how to ›' }).click();
  const guide = page.getByRole('dialog', { name: 'how to · goblet squat' });
  await expect(guide).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(guide).toHaveCount(0);
  await expect(addSheet.getByLabel('notes')).toHaveValue(/elbows track inside your knees/);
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
  const inspect = rdlOffline.getByRole('button', { name: 'muscle view' });
  await inspect.click();
  await expect(inspect).toHaveAttribute('aria-pressed', 'true');
  await expect(rdlOffline.getByRole('img', { name: /muscle view · glutes, hamstrings/ })).toBeVisible();
  const frozen = await slider.inputValue();
  await rdlOffline.getByRole('button', { name: 'side', exact: true }).click();
  await expect(slider).toHaveValue(frozen);
  await inspect.click();
  await expect(rdlOffline.getByRole('button', { name: '3/4' })).toHaveAttribute('aria-pressed', 'true');
  await expect(slider).not.toHaveValue(frozen);
  await inspect.click();
  await slider.fill('700');
  await expect(inspect).toHaveAttribute('aria-pressed', 'false');
  await expect(rdlOffline.getByRole('button', { name: 'resume demo' })).toBeVisible();
  await inspect.click();
  await rdlOffline.getByRole('button', { name: 'resume demo' }).click();
  await expect(canvas).toBeVisible();
  await expect(slider).not.toHaveValue('700');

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

// The picker works in a blank workout. Keep the catalog sweep independent of program templates.
async function openBlankWorkout(page: Page, who: string) {
  await signIn(page, uniqueEmail(who));
  await page.getByRole('button', { name: '＋ one-off' }).click();
  const sheet = page.getByRole('dialog', { name: 'one-off workout' });
  await sheet.getByLabel('name').fill('exercise demos');
  await sheet.getByRole('button', { name: '▶ start workout' }).click();
  await expect(page.getByRole('timer', { name: 'workout timer' })).toBeVisible();
}

test('the MP4 fallback repeats a shrug and stops on the dead hang and plank', async ({ page }) => {
  const h264 = await page.evaluate(() => document.createElement('video').canPlayType('video/mp4; codecs="avc1.64001E"'));
  test.skip(!h264, 'This browser build has no H.264 decoder');
  await page.route('**/exercise-media/*.track', route => route.abort());
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await openBlankWorkout(page, 'clip-fallback');
  const add = page.getByRole('dialog', { name: 'add exercise' });
  await page.getByRole('button', { name: '+ add exercise' }).click();
  for (const exercise of ['dumbbell shrug', 'dead hang', 'plank']) {
    await add.getByLabel('name').fill(exercise);
    await add.getByRole('button', { name: 'how to ›' }).click();
    const sheet = page.getByRole('dialog', { name: 'how to · ' + exercise });
    await sheet.getByRole('button', { name: /play demo/ }).click();
    await sheet.getByRole('button', { name: 'use video' }).click();
    await sheet.getByRole('button', { name: /play demo/ }).click();
    const video = sheet.locator('video');
    await expect(video).toHaveAccessibleName(exercise + ' demo');
    await expect.poll(() => video.evaluate((el: HTMLVideoElement) => el.currentTime)).toBeGreaterThan(0);
    await expect(video).toHaveJSProperty('loop', exercise === 'dumbbell shrug');
    await expect(sheet).toContainText('saved offline');
    if (exercise !== 'dumbbell shrug') {
      await video.evaluate((el: HTMLVideoElement) => { el.currentTime = el.duration - 0.15; });
      await expect(video).toHaveJSProperty('ended', true);
      await video.evaluate((el: HTMLVideoElement) => el.play());
      await expect(video).toHaveJSProperty('ended', false);
    }
    await page.keyboard.press('Escape');
    await expect(sheet).toHaveCount(0);
    await expect(add.getByLabel('name')).toHaveValue(exercise);
  }
  await page.keyboard.press('Escape');
  await expect(add).toHaveCount(0);
});

// Reduced motion opens on a still: a quarter into a loop, the end of a hold, or
// the key pose of a jump or carry. Playing a one-shot still shows all of it.
const stills = { 'bodyweight squats': 0.25, 'front lever': 1, 'box jump': 0.29, "dumbbell farmer's walk": 0.5 };

test('reduced motion opens 3D demos on a representative pose and plays one-shots from the start', async ({ page }) => {
  test.setTimeout(120_000); // Plays several demos through in software WebGL.
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await openBlankWorkout(page, 'still-3d');
  await page.getByRole('button', { name: '+ add exercise' }).click();
  const add = page.getByRole('dialog', { name: 'add exercise' });
  for (const [exercise, still] of Object.entries(stills)) {
    await add.getByLabel('name').fill(exercise);
    await add.getByRole('button', { name: 'how to ›' }).click();
    const sheet = page.getByRole('dialog', { name: 'how to · ' + exercise });
    await sheet.getByRole('button', { name: /play demo/ }).click();
    await expect(sheet.locator('canvas')).toBeVisible();
    const slider = sheet.getByRole('slider', { name: 'demo position' });
    await expect.poll(async () => Number(await slider.inputValue())).toBeCloseTo(still * 1000, 0);
    const resume = sheet.getByRole('button', { name: 'resume demo' });
    if (still !== 0.25) {
      // The slider follows playback, so record every position it passes through.
      await slider.evaluate((el: HTMLInputElement) => {
        const seen: number[] = [];
        Object.assign(window, { seen });
        const step = () => { seen.push(Number(el.value)); if (el.isConnected) requestAnimationFrame(step); };
        requestAnimationFrame(step);
      });
      // The hold is replayed after it finishes too.
      for (let run = 0; run < (still === 1 ? 2 : 1); run++) {
        await page.evaluate(() => { (window as unknown as { seen: number[] }).seen.length = 0; });
        await resume.click();
        await expect(sheet.getByRole('button', { name: 'pause demo' })).toBeVisible();
        await expect(resume).toBeVisible({ timeout: 10_000 });
        await expect(slider).toHaveValue('1000');
        expect(await page.evaluate(() => Math.min(...(window as unknown as { seen: number[] }).seen)), exercise).toBeLessThan(200);
      }
      if (exercise !== 'box jump') {
        await page.keyboard.press('Escape');
        await expect(sheet).toHaveCount(0);
        continue;
      }
      // A position the lifter chose is kept.
      await slider.fill('600');
      await page.evaluate(() => { (window as unknown as { seen: number[] }).seen.length = 0; });
      await resume.click();
      await expect(slider).toHaveValue('1000', { timeout: 10_000 });
      expect(await page.evaluate(() => Math.min(...(window as unknown as { seen: number[] }).seen)), exercise).toBeGreaterThanOrEqual(600);
    }
    await page.keyboard.press('Escape');
    await expect(sheet).toHaveCount(0);
  }
});

test('reduced motion opens the MP4 fallback on the same pose without playing it', async ({ page }) => {
  const h264 = await page.evaluate(() => document.createElement('video').canPlayType('video/mp4; codecs="avc1.64001E"'));
  test.skip(!h264, 'This browser build has no H.264 decoder');
  await page.route('**/exercise-media/*.track', route => route.abort());
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await openBlankWorkout(page, 'still-clip');
  await page.getByRole('button', { name: '+ add exercise' }).click();
  const add = page.getByRole('dialog', { name: 'add exercise' });
  for (const [exercise, still] of Object.entries(stills)) {
    await add.getByLabel('name').fill(exercise);
    await add.getByRole('button', { name: 'how to ›' }).click();
    const sheet = page.getByRole('dialog', { name: 'how to · ' + exercise });
    await sheet.getByRole('button', { name: /play demo/ }).click();
    await sheet.getByRole('button', { name: 'use video' }).click();
    await sheet.getByRole('button', { name: /play demo/ }).click();
    const video = sheet.locator('video');
    await expect.poll(() => video.evaluate((el: HTMLVideoElement) => el.currentTime / el.duration)).toBeCloseTo(still, 1);
    await expect(video).toHaveJSProperty('paused', true);
    if (still !== 0.25) {
      const lowest = await video.evaluate(async (el: HTMLVideoElement) => {
        await el.play();
        await new Promise((resolve) => el.addEventListener('timeupdate', resolve, { once: true }));
        return el.currentTime / el.duration;
      });
      expect(lowest, exercise).toBeLessThan(0.25);
      await expect(video).toHaveJSProperty('ended', true, { timeout: 10_000 });
      // The finished demo stays on its last frame and can be replayed.
      expect(await video.evaluate((el: HTMLVideoElement) => el.currentTime / el.duration)).toBeCloseTo(1, 1);
      await video.evaluate((el: HTMLVideoElement) => el.play());
      await expect(video).toHaveJSProperty('ended', false);
    }
    await page.keyboard.press('Escape');
    await expect(sheet).toHaveCount(0);
  }
});

// Slider position (of 1000) for each demo's key pose: the deepest bend unless noted.
const keyPose: Record<string, number> = {
  'kettlebell swing': 480, // backswing, bell between the thighs
  'dead bug': 250, // one side fully extended
  plank: 1000, // the held position at the end of the setup
  'side plank': 1000,
  'hollow body hold': 1000,
  'dead hang': 1000,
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

// Read in the same frame as the redraw, before the browser composites the
// figure over the sheet. Both reference themes have green highlights. To
// detect contact with the silhouette, isolate the strokes in red.
function sampleCanvas(canvas: Locator, isolateOutlines = false) {
  return canvas.evaluate(async (el: HTMLCanvasElement, isolate) => {
    const root = document.documentElement;
    const style = root.style;
    const saved = style.cssText;
    try {
      if (isolate) {
        for (const name of ['--color-raised', '--color-line', '--accent']) style.setProperty(name, '#000');
        for (const name of ['--color-panel', '--color-faint']) style.setProperty(name, '#f00');
      } else {
        // The paused renderer discards its drawing buffer after presenting.
        // Request a fresh draw with the same theme, including when inspecting.
        root.setAttribute('data-theme', root.dataset.theme!);
      }
      // Let the theme observer queue its draw, and read in that same frame.
      await Promise.resolve();
      await new Promise(requestAnimationFrame);
      const gl = el.getContext('webgl2')!;
      const { width, height } = el;
      const data = new Uint8Array(width * height * 4);
      gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, data);
      let ink = 0, contacts = 0, halfMargin = width, skinPixels = 0;
      const highlights: [number, number] = [0, 0];
      for (let i = 0; i < data.length; i += 4) {
        if (!isolate) {
          if (data[i + 1]! > Math.max(data[i]!, data[i + 2]!) + 25) highlights[i / 4 % width < width / 2 ? 0 : 1]++;
          continue;
        }
        // Compare against alpha so a partly covered pixel can still show a
        // stroke. The neutral rim alone reaches at most 24% linear (~53% sRGB).
        const alpha = data[i + 3]!;
        if (alpha > 240) {
          // Skin was painted black and red. Exclude neutral props such as
          // the wall in wall ball when estimating the area of the figure.
          if (data[i + 1]! < 32 && data[i + 2]! < 32) skinPixels++;
          const x = i / 4 % width;
          halfMargin = Math.min(halfMargin, x, width - 1 - x, Math.abs(width / 2 - x));
        }
        if (alpha < 128 || data[i]! - data[i + 1]! < 0.56 * alpha) continue;
        ink++;
        const a = i + 3;
        if (data[a - 4]! < 64 || data[a + 4]! < 64 ||
            data[a - width * 4]! < 64 || data[a + width * 4]! < 64) contacts++;
      }
      return { highlights, ink, contacts, skinPixels, halfMargin: halfMargin / width };
    } finally {
      if (isolate) style.cssText = saved;
    }
  }, isolateOutlines);
}

// Presses a view button (if given) and hashes what the canvas draws next, all inside the page. A
// Playwright click plus a composited screenshot costs several times the drawing itself in software WebGL.
function drawnFrame(canvas: Locator, view?: string): Promise<string> {
  return canvas.evaluate(async (el: HTMLCanvasElement, name) => {
    if (name) {
      const buttons = el.closest('[role="dialog"]')!.querySelectorAll('button');
      const button = Array.from(buttons).find((b) => b.textContent!.trim() === name)!;
      button.click();
      await Promise.resolve();
      if (button.getAttribute('aria-pressed') !== 'true') throw new Error(`${name} did not switch on`);
    }
    // The paused renderer discards its drawing buffer after presenting, so ask for a fresh draw and
    // read it in that same frame (as sampleCanvas does).
    const root = document.documentElement;
    root.setAttribute('data-theme', root.dataset.theme!);
    await Promise.resolve();
    await new Promise(requestAnimationFrame);
    const gl = el.getContext('webgl2')!;
    const pixels = new Uint32Array(el.width * el.height);
    gl.readPixels(0, 0, el.width, el.height, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(pixels.buffer));
    let hash = 0x811c9dc5, blank = true;
    for (const pixel of pixels) {
      if (pixel !== pixels[0]) blank = false;
      hash = Math.imul(hash ^ pixel, 0x01000193);
    }
    if (blank) throw new Error('The canvas is blank');
    return `${el.width}x${el.height}:${hash >>> 0}`;
  }, view);
}

// One login covers a group, so the sweep grows by whole tests instead of outgrowing one timeout.
// The ten pilot demos stay in a single session, to keep opening many viewers in a row covered. They
// also tap each control and compare what the browser composites. The rest press and compare in the page.
const PILOT = 10;
// REVIEW_SHOTS=1 saves the full player at every angle and theme (nine PNGs a demo) for a visual review.
const REVIEW_SHOTS = Boolean(process.env.REVIEW_SHOTS);
const GROUP = 8;
const allAngleContours = new Set([
  'dumbbell shrug', 'dumbbell shoulder press', 'bodyweight lateral raise', 'front squat',
  'dumbbell thrusters', 'seated cable row',
]);
const keys = Object.keys(rig.demos);
const groups = [keys.slice(0, PILOT)];
for (let i = PILOT; i < keys.length; i += GROUP) groups.push(keys.slice(i, i + GROUP));

for (const [index, group] of groups.entries()) {
  test(`3D demos render cleanly across angles and live themes, group ${index + 1}: ${group[0]} to ${group.at(-1)}`, { tag: '@3d' }, async ({ page }, info) => {
    test.setTimeout(120_000);
    const pilot = index === 0;
    let current = 'sign-in';
    const problems: string[] = [];
    page.on('console', (msg) => {
      if (msg.type() === 'error' && /shader|WebGLProgram/i.test(msg.text())) problems.push(`${current}: ${msg.text()}`);
    });
    page.on('pageerror', (error) => problems.push(`${current}: ${error.message}`));
    await page.emulateMedia({ reducedMotion: 'reduce' });
    await openBlankWorkout(page, 'orbit');
    await page.getByRole('button', { name: '+ add exercise' }).click();
    const add = page.getByRole('dialog', { name: 'add exercise' });
    await expect(add).toBeVisible();
    for (const exercise of group) {
      current = exercise;
      await test.step(exercise, async () => {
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
        let previous: string | undefined;
        for (const theme of ['midnight', 'paper']) {
          await page.evaluate((value) => {
            document.documentElement.dataset.theme = value;
            document.documentElement.dataset.scheme = value === 'paper' ? 'light' : 'dark';
          }, theme);
          for (const angle of ['front', '3/4', 'side', 'back']) {
            const pill = sheet.getByRole('button', { name: angle, exact: true });
            let shot: string;
            if (pilot) {
              await pill.click();
              await expect(pill).toHaveAttribute('aria-pressed', 'true');
              shot = (await canvas.screenshot()).toString('base64');
            } else shot = await drawnFrame(canvas, angle);
            if (REVIEW_SHOTS) {
              const name = [exercise.replace(/[^a-z0-9]+/g, '-').replace(/-$/, ''), theme, angle.replace('/', '-')].join('-');
              await player.screenshot({ path: info.outputPath(name + '.png') });
            }
            expect(shot === previous, `${exercise} ${theme} ${angle}`).toBe(false);
            if ((exercise === 'dumbbell shrug' && (angle === 'front' || angle === 'back')) ||
                (exercise === 'single-arm hammer curl' && angle === 'front')) {
              const [left, right] = (await sampleCanvas(canvas)).highlights;
              expect(right).toBeGreaterThan(50);
              if (exercise === 'dumbbell shrug') expect(left).toBeGreaterThan(50);
              else expect(left).toBe(0);
            }
            if (angle === '3/4' && [
              'dumbbell row', 'lat pulldown', 'face pull', 'romanian deadlift', 'leg press',
              'bench press', 'dumbbell bench press', 'chest fly', 'dead bug', 'lateral raise',
            ].includes(exercise)) {
              const [left, right] = (await sampleCanvas(canvas)).highlights;
              expect(left + right, exercise + ' three-quarter highlights').toBeGreaterThan(250);
            }
            if (theme === 'paper' && (angle === '3/4' || allAngleContours.has(exercise))) {
              const { ink, contacts, skinPixels } = await sampleCanvas(canvas, true);
              // Wide shots include the full station or room for a jump. Scale
              // the visibility floor to the figure's area in these shots.
              const minimum = allAngleContours.has(exercise) ? 300 : Math.min(300, Math.max(50, skinPixels / 400));
              expect(ink, exercise + ' ' + angle + ' visible outlines').toBeGreaterThan(minimum);
              expect(contacts, exercise + ' ' + angle + ' outline at silhouette').toBe(0);
            }
            previous = shot;
          }
        }
        const inspect = sheet.getByRole('button', { name: 'muscle view' });
        if (['jumping jacks', 'weighted jumping jacks', 'high knees', 'treadmill', 'stationary bike', 'elliptical'].includes(exercise)) {
          await expect(inspect).toHaveCount(0);
        } else {
          const position = await slider.inputValue();
          await inspect.click();
          await expect(inspect).toHaveAttribute('aria-pressed', 'true');
          if (REVIEW_SHOTS) {
            await player.screenshot({ path: info.outputPath(exercise.replace(/[^a-z0-9]+/g, '-').replace(/-$/, '') + '-muscles.png') });
          }
          const [left, right] = (await sampleCanvas(canvas)).highlights;
          expect(left + right, exercise + ' standing highlights').toBeGreaterThan(100);
          if (['step-up', 'goblet squat', 'chin-up', 'dip'].includes(exercise)) {
            expect(Math.min(left, right), exercise + ' front and rear targets in profile').toBeGreaterThan(50);
          }
          const paired = sheet.getByRole('button', { name: 'front and back', exact: true });
          if (['bird-dog', 'seated spinal twist', 'kettlebell turkish get ups'].includes(exercise)) {
            await expect(paired).toHaveAttribute('aria-pressed', 'true');
            expect(Math.min(left, right), exercise + ' highlights on both figures').toBeGreaterThan(250);
            const { ink, contacts, halfMargin } = await sampleCanvas(canvas, true);
            expect(ink).toBeGreaterThan(600);
            expect(contacts).toBe(0);
            expect(halfMargin, exercise + ' clearance around both figures').toBeGreaterThan(0.01);
          }
          if (exercise === 'single-arm plank') {
            await expect(sheet.getByRole('button', { name: '3/4', exact: true })).toHaveAttribute('aria-pressed', 'true');
            await paired.click();
            const [front, back] = (await sampleCanvas(canvas)).highlights;
            expect(front).toBeGreaterThan(250);
            expect(back).toBe(0);
            await sheet.getByRole('button', { name: 'front', exact: true }).click();
            const single = (await sampleCanvas(canvas)).highlights;
            expect(single[1]).toBeGreaterThan(250);
          }
          await inspect.click();
          await expect(paired).toHaveCount(0);
          await expect(slider).toHaveValue(position);
          await expect(sheet.getByRole('button', { name: 'back', exact: true })).toHaveAttribute('aria-pressed', 'true');
          const restored = pilot ? (await canvas.screenshot()).toString('base64') : await drawnFrame(canvas);
          expect(restored === previous, exercise + ' restored pose').toBe(true);
        }
        if (exercise === 'dumbbell thrusters') {
          // The silhouette buffer must follow the canvas on resize, even while paused.
          const width = () => canvas.evaluate((el: HTMLCanvasElement) => el.width);
          const viewport = page.viewportSize()!, original = await width();
          await page.setViewportSize({ ...viewport, width: 340 });
          await expect.poll(width).toBeLessThan(original);
          const { ink, contacts } = await sampleCanvas(canvas, true);
          expect(ink).toBeGreaterThan(300);
          expect(contacts).toBe(0);
          await page.setViewportSize(viewport);
          await expect.poll(width).toBe(original);
        }
        // Closing the sheet frees its context, so a long sweep never runs the browser out of them.
        const gl = await canvas.evaluateHandle((el: HTMLCanvasElement) => el.getContext('webgl2')!);
        await page.keyboard.press('Escape');
        await expect(sheet).toHaveCount(0);
        await expect(add.getByLabel('name')).toHaveValue(exercise);
        await expect.poll(() => gl.evaluate((ctx) => ctx.isContextLost()), `${exercise} viewer released`).toBe(true);
        await gl.dispose();
        expect(problems, exercise).toEqual([]);
      });
    }
  });
}
