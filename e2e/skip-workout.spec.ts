import { expect, stubGoogle, test } from './fixtures';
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

test('a workout partly logged on another phone: the rest of it can be skipped, and the logged set stays', async ({ page, browser }) => {
  const email = uniqueEmail('two-phones');
  await signIn(page, email);
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('65');
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await page.goto('/#/sync');
  await expect(page.getByText('nothing waiting')).toBeVisible();

  // The other phone has the logged set, but not the workout in progress.
  const context = await browser.newContext({ viewport: { width: 390, height: 844 } });
  await stubGoogle(context);
  const other = await context.newPage();
  await other.goto('/');
  await other.getByLabel('email').fill(email);
  await other.getByRole('button', { name: 'email me a code' }).click();
  await other.getByLabel('code from the email').fill('123456');
  await other.getByRole('button', { name: 'sign in' }).click();
  const strengthA = other.getByRole('list', { name: 'week 1 workouts' }).getByRole('button', { name: /^strength a/ });
  await strengthA.click();
  await expect(other.getByRole('button', { name: 'skip workout', exact: true })).toHaveCount(0);
  await other.getByRole('button', { name: 'skip the rest' }).click();
  await expect(other.getByRole('status')).toContainText('rest of strength a skipped');

  // Some of it was done, so it reads done, and can't be unskipped.
  await expect(strengthA).toContainText('✓ done');
  await strengthA.click();
  await expect(other.getByText('already done this week.')).toBeVisible();
  await expect(other.getByRole('button', { name: 'unskip workout' })).toHaveCount(0);
  await other.getByRole('button', { name: 'choose another workout' }).click();
  await other.getByRole('button', { name: 'report' }).click();
  await expect(other.getByText(/^1 of \d+ sets done/)).toBeVisible();
  await context.close();
});
