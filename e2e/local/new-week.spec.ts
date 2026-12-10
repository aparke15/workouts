import type { Page } from '@playwright/test';
import { expect, test } from '../fixtures';
import { createFromTemplate, startWorkout } from '../helpers';

/* In a build without sync: there, nothing else redraws the screen while it's left open. */

async function logOneSquat(page: Page) {
  await page.goto('/');
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('65');
  await page.getByRole('region', { name: 'set 1 logger' }).getByRole('button', { name: '✓ set complete' }).click();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: 'end workout' }).click();
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  return page.getByRole('region', { name: 'sets per muscle' });
}

test('when a new week starts with progress open, it shows the new week, updates last trained and drops the picked muscle', async ({ page }) => {
  // A Saturday evening: the next week starts at midnight.
  await page.clock.install({ time: new Date(2027, 0, 9, 20) });
  const muscles = await logOneSquat(page);
  const readout = muscles.locator('p[aria-live="polite"]');
  const chip = (name: string) => muscles.getByRole('group', { name: 'no sets' }).getByRole('button', { name, exact: true });

  await muscles.getByRole('button', { name: 'quads: 1 set, last trained today', exact: true }).click();
  await expect(readout).toHaveText('quads · 1 set · today · dumbbell back squat');
  await page.clock.fastForward('05:00:00');
  await expect(readout).toHaveText('no sets this week yet');
  // In the new week, yesterday's muscles (including helping adductors) show "yesterday", others "not yet".
  await expect(chip('quads yesterday')).toBeVisible();
  await expect(chip('adductors yesterday')).toBeVisible();
  await expect(chip('chest not yet')).toBeVisible();
  // Earlier weeks show no last-trained text on rows or chips.
  await muscles.getByRole('button', { name: 'earlier week' }).click();
  await expect(readout).toHaveText('most: glutes, quads · 1 set');
  await expect(muscles.getByRole('button', { name: 'quads: 1 set', exact: true })).toBeVisible();
  await expect(chip('chest')).toBeVisible();
});

test('when midnight passes mid-week with progress open, "today" turns into "yesterday" and then "2 days ago"', async ({ page }) => {
  // A Tuesday late evening: staying in the same week across midnight.
  await page.clock.install({ time: new Date(2027, 0, 5, 23) });
  const muscles = await logOneSquat(page);
  const row = (name: string) => muscles.getByRole('button', { name, exact: true });

  await expect(row('quads: 1 set, last trained today')).toBeVisible();
  await expect(row('adductors: 0.5 sets, last trained today')).toBeVisible();
  await page.clock.fastForward('02:00:00');
  await expect(row('quads: 1 set, last trained yesterday')).toBeVisible();
  await expect(row('adductors: 0.5 sets, last trained yesterday')).toBeVisible();
  await page.clock.fastForward('24:00:00');
  await expect(row('quads: 1 set, last trained 2 days ago')).toBeVisible();
  await expect(row('adductors: 0.5 sets, last trained 2 days ago')).toBeVisible();
});
