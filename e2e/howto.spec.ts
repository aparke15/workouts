import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('how-tos stay out of the main bundle and are precached for offline', () => {
  const assetsDir = join(process.cwd(), 'dist', 'assets');
  const files = readdirSync(assetsDir);
  const mainJs = files.find((f) => /^index-.*\.js$/.test(f));
  const howtosJs = files.find((f) => /^howtos-.*\.js$/.test(f));
  expect(mainJs).toBeTruthy();
  expect(howtosJs).toBeTruthy();
  // Main chunk must not include how-to body copy.
  const mainText = readFileSync(join(assetsDir, mainJs!), 'utf8');
  expect(mainText).not.toContain('elbows track inside your knees');
  // How-to chunk stays under the 600 KB raw budget and is precached by the service worker.
  expect(statSync(join(assetsDir, howtosJs!)).size).toBeLessThan(600_000);
  const sw = readFileSync(join(process.cwd(), 'dist', 'sw.js'), 'utf8');
  expect(sw).toContain(howtosJs!);
});

test('exercise how-tos: lazy in logger, works offline, fills cues in form, opens in swap sheet', async ({ context, page }) => {
  // Track network requests for the lazy howtos chunk.
  const howtoChunkRequests: string[] = [];
  page.on('request', (req) => {
    if (/howtos-[^/]+\.js/i.test(req.url())) howtoChunkRequests.push(req.url());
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
  await page.getByRole('button', { name: 'back', exact: true }).click();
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

  // Offline: after service worker activates, a fresh page offline still opens a different exercise's how-to.
  await page.evaluate(async () => {
    if ('serviceWorker' in navigator) await navigator.serviceWorker.ready;
  });
  await context.setOffline(true);
  await page.reload();
  await expect(page.getByRole('button', { name: /romanian deadlift/ })).toBeVisible();
  await page.getByRole('button', { name: /romanian deadlift/ }).click();
  const rdlToggle = page.getByRole('region', { name: 'how to' }).getByRole('button', { name: 'how to' });
  await rdlToggle.click();
  await expect(page.getByRole('region', { name: 'how to' })).toContainText('mainly hamstrings, glutes');
  await context.setOffline(false);
});
