import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('a superset: linked in the day editor, then one set of each in turn with a rest after each round', async ({ page }) => {
  await signIn(page, uniqueEmail('lifter'));
  await createFromTemplate(page);

  // Squat and press become a superset.
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'edit program' }).click();
  await page.getByRole('button', { name: /^strength a/ }).click();
  const link = page.getByRole('button', { name: 'superset with overhead press' });
  await expect(link).toHaveAttribute('aria-pressed', 'false');
  await link.click();
  await expect(link).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('button', { name: /^A1 dumbbell back squat/ })).toBeVisible();
  await expect(page.getByRole('button', { name: /^A2 overhead press/ })).toBeVisible();

  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await startWorkout(page, 'strength a');
  await expect(page.getByRole('region', { name: 'superset' })).toContainText('dumbbell back squat');
  await expect(page.getByRole('region', { name: 'superset' })).toContainText('overhead press');

  // Squat, then straight to the press with no rest.
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(page.getByRole('navigation', { name: 'superset' })).toBeVisible();
  await page.getByLabel('weight', { exact: true }).fill('65');
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('overhead press');
  await expect(page.getByRole('timer', { name: 'rest timer' })).toHaveCount(0);

  // The press ends the round: rest, and back to the squat for set 2.
  await page.getByLabel('weight', { exact: true }).fill('45');
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('dumbbell back squat');
  await expect(page.getByRole('timer', { name: 'rest timer' })).toContainText('dumbbell back squat + overhead press');
  await expect(page.getByRole('button', { name: 'set 1' })).toContainText('65 lb / side × 12');
  await expect(page.getByRole('region', { name: 'set 2 logger' })).toBeVisible();
});
