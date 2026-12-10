import { expect, test } from '../fixtures';
import { createFromTemplate, startWorkout } from '../helpers';

/* In a build without sync: there, nothing else redraws the screen while it's left open. */

test('when a new week starts with progress open, it shows the new week and drops the picked muscle', async ({ page }) => {
  // A Saturday evening: the next week starts at midnight.
  await page.clock.install({ time: new Date(2027, 0, 9, 20) });
  await page.goto('/');
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('65');
  await page.getByRole('region', { name: 'set 1 logger' }).getByRole('button', { name: '✓ set complete' }).click();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: 'end workout' }).click();
  await page.getByRole('button', { name: 'progress', exact: true }).click();

  const muscles = page.getByRole('region', { name: 'sets per muscle' });
  const readout = muscles.locator('p[aria-live="polite"]');
  await muscles.getByRole('button', { name: 'quads: 1 set' }).click();
  await expect(readout).toHaveText('quads · 1 set · dumbbell back squat');
  await page.clock.fastForward('05:00:00');
  await expect(readout).toHaveText('no sets this week yet');
  await muscles.getByRole('button', { name: 'earlier week' }).click();
  await expect(readout).toHaveText('most: glutes, quads · 1 set');
});
