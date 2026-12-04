import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('deleting a program asks first only when it has training to lose', async ({ page }) => {
  const asked: string[] = [];
  await signIn(page, uniqueEmail('deleter'));

  // No training yet: it goes straight away, with the undo toast.
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  page.once('dialog', (d) => {
    asked.push(d.message());
    void d.dismiss();
  });
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'delete', exact: true }).click();
  await expect(page.getByRole('status')).toContainText('deleted');
  await expect(page.getByText('no programs yet')).toBeVisible();
  expect(asked).toEqual([]);
  page.removeAllListeners('dialog');

  // With a finished workout, delete asks, and says what goes and what to do instead.
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('65');
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await page.getByRole('button', { name: 'skip rest' }).click();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: 'end workout' }).click();
  await expect(page.getByRole('button', { name: /^strength a.*done/ })).toBeVisible();

  page.once('dialog', (d) => {
    asked.push(d.message());
    void d.dismiss();
  });
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'delete', exact: true }).click();
  await expect.poll(() => asked.length).toBe(1);
  expect(asked[0]).toMatch(/workouts and logged sets will disappear from the calendar and progress.*end the program instead/);
  // Cancelled: it's still here.
  await expect(page.getByRole('button', { name: 'current program' })).toBeVisible();

  page.once('dialog', (d) => void d.accept());
  await page.getByRole('button', { name: 'delete', exact: true }).click();
  await expect(page.getByRole('status')).toContainText('deleted');
  await expect(page.getByRole('button', { name: 'current program' })).toHaveCount(0);
});
