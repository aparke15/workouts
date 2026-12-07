import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

/** A datetime-local value, moved by some minutes (read and written as local time, as the page does). */
const shift = (value: string, minutes: number) => {
  const d = new Date(new Date(value).getTime() + minutes * 60_000);
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`;
};

test('a finished workout opens from the calendar to fix its times, or to delete it', async ({ page }) => {
  await signIn(page, uniqueEmail('lifter'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: 'end workout' }).click();
  await expect(page.getByRole('status')).toContainText('workout done');

  // On the calendar, the workout opens to its times.
  await page.getByRole('button', { name: 'calendar', exact: true }).last().click();
  await page.getByRole('button', { name: 'edit strength a' }).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('strength a');
  const started = page.getByLabel('started');
  const ended = page.getByLabel('ended');
  const minutes = page.getByLabel('time working out (minutes)');
  const save = page.getByRole('button', { name: 'save' });
  await expect(minutes).toHaveValue('0');
  await expect(save).toBeDisabled();

  // An end before the start won't save.
  const end = await ended.inputValue();
  await ended.fill(shift(end, -24 * 60));
  await expect(page.getByText('it has to end after it starts')).toBeVisible();
  await expect(save).toBeDisabled();
  await ended.fill(end);

  // It really started an hour and a half earlier: the time follows, and can be trimmed for a pause.
  await started.fill(shift(end, -90));
  await expect(minutes).toHaveValue('90');
  await minutes.fill('75');
  await save.click();
  await expect(page.getByRole('status')).toContainText('workout updated');
  await expect(page.getByRole('button', { name: 'edit strength a' })).toContainText('1:15:00');

  // Kept: it opens again as saved.
  await page.getByRole('button', { name: 'edit strength a' }).click();
  await expect(minutes).toHaveValue('75');
  await expect(started).toHaveValue(shift(end, -90));

  // Deleting takes it off the calendar (with an undo); its sets stay logged.
  await page.getByRole('button', { name: 'delete workout' }).click();
  await expect(page.getByRole('status')).toContainText('strength a deleted');
  await expect(page.getByText('0 workouts this month')).toBeVisible();
  await page.getByRole('button', { name: 'undo' }).click();
  await expect(page.getByText('1 workout this month')).toBeVisible();
});
