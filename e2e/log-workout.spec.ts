import { expect, test } from '@playwright/test';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

test('log a workout on a phone: goal sets in one tap, a missed set, rest timer, progress on today', async ({ page }) => {
  // A new account starts empty: no default program.
  await signIn(page, uniqueEmail('lifter'));
  await expect(page.getByText('no programs yet')).toBeVisible();
  await createFromTemplate(page);

  // Today auto-picks the first unfinished day of week 1.
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('strength a');
  await expect(page.getByText('week 1 of 6')).toBeVisible();

  // Tap 1: open the exercise. Tap 2: log the set at goal.
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(page.getByText('goal 65 lb × 12').first()).toBeVisible();
  await page.getByRole('button', { name: '✓ same as goal' }).click();

  // Rest timer starts automatically.
  await expect(page.getByRole('timer', { name: 'rest timer' })).toBeVisible();
  await page.getByRole('button', { name: 'skip rest' }).click();

  // Set 2: miss by two reps.
  await page.getByRole('button', { name: 'decrease reps' }).click();
  await page.getByRole('button', { name: 'decrease reps' }).click();
  await page.getByRole('button', { name: '✓ done' }).click();

  // Set 3 at goal.
  await page.getByRole('button', { name: '✓ same as goal' }).click();

  await expect(page.getByText('all sets logged')).toBeVisible();
  const set1 = page.getByRole('button', { name: 'set 1' });
  const set2 = page.getByRole('button', { name: 'set 2' });
  await expect(set1).toContainText('65 lb × 12');
  await expect(set1).toHaveClass(/border-hit/);
  await expect(set2).toContainText('65 lb × 10');
  await expect(set2).toHaveClass(/border-miss/);

  // Moves on to the next exercise in the day.
  await page.getByRole('button', { name: /next: overhead press/ }).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('overhead press');

  // Data survives a reload (IndexedDB), and today shows progress.
  await page.reload();
  await page.getByRole('button', { name: 'today' }).click();
  const squatCard = page.getByRole('button', { name: /dumbbell back squat/ });
  await expect(squatCard.locator('span.bg-hit')).toHaveCount(2);
  await expect(squatCard.locator('span.bg-miss')).toHaveCount(1);
});
