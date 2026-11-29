import { expect, test } from '@playwright/test';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('a workout on a phone: pick it, start it, log sets, finish, and it marks the calendar', async ({ page }) => {
  // A new account starts empty: no default program.
  await signIn(page, uniqueEmail('lifter'));
  await expect(page.getByText('no programs yet')).toBeVisible();
  // Individuals can join a trainer but not add clients.
  await page.getByRole('button', { name: 'programs' }).click();
  await page.getByRole('button', { name: 'switch' }).click();
  const sheet = page.getByRole('dialog', { name: 'switch' });
  await expect(sheet.getByRole('button', { name: 'join a trainer' })).toBeVisible();
  await expect(sheet.getByRole('button', { name: '+ add a client' })).toHaveCount(0);
  await page.keyboard.press('Escape');

  await createFromTemplate(page);

  // Today suggests the first unfinished day; it starts when you say so.
  await expect(page.getByText('week 1 of 6')).toBeVisible();
  await expect(page.getByRole('button', { name: /^strength a.*up next/ })).toBeVisible();
  await startWorkout(page, 'strength a');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('strength a');

  // Pausing stops the workout until it's resumed.
  await page.getByRole('button', { name: '❚❚ pause' }).click();
  await expect(page.getByText('paused. resume to keep logging.')).toBeVisible();
  await page.getByRole('button', { name: '▶ resume' }).click();

  // Open the exercise; one tap logs the set at goal, with a cheer.
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(page.getByText('goal 65 lb × 12').first()).toBeVisible();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('status')).toContainText(/goal hit|on target|nailed it/);

  // Rest timer starts automatically.
  await expect(page.getByRole('timer', { name: 'rest timer' })).toBeVisible();
  await page.getByRole('button', { name: 'skip rest' }).click();

  // Set 2: two reps short. Same button; it just goes into the report.
  await page.getByRole('button', { name: 'decrease reps' }).click();
  await page.getByRole('button', { name: 'decrease reps' }).click();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('button', { name: 'set 2' })).toContainText('65 lb × 10');

  // Set 3 at goal.
  await page.getByRole('button', { name: '✓ set complete' }).click();

  await expect(page.getByText('all sets logged')).toBeVisible();
  const set1 = page.getByRole('button', { name: 'set 1' });
  const set2 = page.getByRole('button', { name: 'set 2' });
  await expect(set1).toContainText('65 lb × 12');
  await expect(set1).toHaveClass(/border-hit/);
  await expect(set2).toContainText('65 lb × 10');
  await expect(set2).toHaveClass(/border-miss/);

  // The workout survives a reload.
  await page.reload();
  await page.getByRole('button', { name: 'today' }).click();
  const squatCard = page.getByRole('button', { name: /dumbbell back squat/ });
  await expect(squatCard.locator('span.bg-hit')).toHaveCount(2);
  await expect(squatCard.locator('span.bg-miss')).toHaveCount(1);

  // Finish early: the rest is skipped, and today's date gets a mark.
  await page.getByRole('button', { name: 'finish workout (skip remaining sets)' }).click();
  await expect(page.getByRole('status')).toContainText('workout done');
  await expect(page.getByRole('button', { name: /^strength a.*done/ })).toBeVisible();
  await expect(page.getByLabel('1 workout')).toBeVisible();

  // The report counts every set so far.
  await page.getByRole('button', { name: 'program', exact: true }).click();
  await page.getByRole('button', { name: 'report' }).click();
  await expect(page.getByText(/3 of \d+ sets done/)).toBeVisible();
  await expect(page.getByText('in progress, week 1 of 6')).toBeVisible();

  // The calendar shows it too.
  await page.goto('/#/calendar');
  await expect(page.getByText('1 workout this month')).toBeVisible();
});
