import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('skipping a workout: undo it, unskip it, do it after all, and skipping a whole week moves the program on', async ({ page }) => {
  await signIn(page, uniqueEmail('skipper'));
  await createFromTemplate(page);
  const week1 = page.getByRole('list', { name: 'week 1 workouts' });
  const strengthA = week1.getByRole('button', { name: /^strength a/ });
  const skip = page.getByRole('button', { name: 'skip workout', exact: true });

  // Skipped, then undone from the toast.
  await strengthA.click();
  await skip.click();
  await expect(page.getByRole('status')).toContainText('strength a skipped');
  await expect(strengthA).toContainText('skipped');
  await page.getByRole('button', { name: 'undo' }).click();
  await expect(strengthA).toContainText('up next');

  // Skipped, then unskipped later on.
  await strengthA.click();
  await skip.click();
  await strengthA.click();
  await expect(page.getByText('skipped this week.')).toBeVisible();
  await page.getByRole('button', { name: 'unskip workout' }).click();
  await expect(skip).toBeVisible();

  // Skipped, then done after all: its sets are open again.
  await skip.click();
  await startWorkout(page, 'strength a');
  await expect(page.getByText('every set logged')).toHaveCount(0);
  await page.getByRole('button', { name: 'discard workout' }).click();
  await expect(strengthA).toContainText('up next');

  // Not ahead of time: only the week the program is on can be skipped.
  await page.getByRole('button', { name: 'later week' }).click();
  await page.getByRole('list', { name: 'week 2 workouts' }).getByRole('button', { name: /^strength a/ }).click();
  await expect(page.getByRole('button', { name: '▶ start workout' })).toBeVisible();
  await expect(skip).toHaveCount(0);
  await page.getByRole('button', { name: 'choose another workout' }).click();
  await page.getByRole('button', { name: 'this week', exact: true }).click();

  // Skip every workout of the week: on to week 2, with nothing on the calendar.
  // Picked by name: "up next" can still be on the one just skipped for a moment.
  for (const name of ['strength a', 'cardio a', 'strength b', 'cardio b', 'strength c']) {
    await week1.getByRole('button', { name: new RegExp(`^${name}`) }).click();
    await skip.click();
    await expect(page.getByRole('status')).toContainText(`${name} skipped`);
  }
  await expect(page.getByText('on week 2 of 6')).toBeVisible();
  await expect(page.getByRole('list', { name: 'week 2 workouts' }).getByRole('button', { name: /^strength a.*up next/ })).toBeVisible();
  await expect(page.getByLabel('1 workout', { exact: true })).toHaveCount(0);
});
