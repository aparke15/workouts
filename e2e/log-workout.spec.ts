import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('a workout on a phone: pick it, start it, log and add sets, add an exercise, end it, and it marks the calendar', async ({ page }) => {
  // A new account starts empty: no default program.
  await signIn(page, uniqueEmail('lifter'));
  await expect(page.getByText('no programs yet')).toBeVisible();
  await expect(page.getByRole('button', { name: 'current program' })).toHaveCount(0);
  // The account tab says who's signed in. Individuals can join a trainer but not add clients.
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByRole('region', { name: 'signed in as' })).toContainText('individual account');
  await expect(page.getByRole('region', { name: 'signed in as' })).toContainText('@example.test');
  await page.getByRole('button', { name: 'switch' }).click();
  const sheet = page.getByRole('dialog', { name: 'switch' });
  await expect(sheet.getByRole('button', { name: 'join a trainer' })).toBeVisible();
  await expect(sheet.getByRole('button', { name: '+ add a client' })).toHaveCount(0);
  await page.keyboard.press('Escape');
  await page.getByRole('button', { name: 'workout', exact: true }).click();

  await createFromTemplate(page);

  // The current program is open: its weeks, and this week's workouts. The first unfinished one is suggested.
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  const weeks = page.getByRole('group', { name: /^weeks of / });
  const allWeeks = page.getByRole('dialog', { name: 'weeks' });
  await expect(weeks.getByRole('button', { name: 'earlier week' })).toBeDisabled();
  await weeks.getByRole('button', { name: 'later week' }).click();
  await expect(page.getByRole('list', { name: 'week 2 workouts' })).toBeVisible();
  // Any week from the sheet, then straight back to this week.
  await weeks.getByRole('button', { name: 'week 2', exact: true }).click();
  await expect(allWeeks.getByRole('button', { name: /^week / })).toHaveCount(6);
  await expect(allWeeks.getByRole('button', { name: 'week 2', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await expect(allWeeks.getByRole('button', { name: 'week 2', exact: true })).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(weeks.getByRole('button', { name: 'week 2', exact: true })).toBeFocused();
  // Stepping onto the first week disables the arrow: focus goes to the week instead of getting lost.
  await weeks.getByRole('button', { name: 'earlier week' }).press('Enter');
  await expect(weeks.getByRole('button', { name: 'week 1 (this week)' })).toBeFocused();
  await page.keyboard.press('Enter');
  await allWeeks.getByRole('button', { name: 'week 6' }).click();
  await expect(allWeeks).toHaveCount(0);
  await expect(page.getByRole('list', { name: 'week 6 workouts' })).toBeVisible();
  await expect(weeks.getByRole('button', { name: 'week 6' })).toBeFocused();
  await expect(weeks.getByRole('button', { name: 'later week' })).toBeDisabled();
  await weeks.getByRole('button', { name: 'this week' }).click();
  await expect(weeks.getByRole('button', { name: 'week 1 (this week)' })).toBeFocused();
  await expect(page.getByRole('list', { name: 'week 1 workouts' })).toBeVisible();
  await expect(page.getByRole('button', { name: /^strength a.*up next/ })).toBeVisible();
  await startWorkout(page, 'strength a');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('strength a');

  // Pausing stops the workout until it's resumed.
  await page.getByRole('button', { name: '❚❚ pause' }).click();
  await expect(page.getByText('paused. resume to keep logging.')).toBeVisible();
  await page.getByRole('button', { name: '▶ resume' }).click();

  // Open the exercise. Templates leave start weights blank, so the goal is reps until a weight is
  // logged: type it on the first set. One tap logs the set, with a cheer for hitting the reps.
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(page.getByText('goal 12 reps').first()).toBeVisible();
  await page.getByLabel('weight', { exact: true }).fill('65');
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('status')).toContainText(/goal hit|on target|nailed it/);

  // Rest timer starts automatically.
  await expect(page.getByRole('timer', { name: 'rest timer' })).toBeVisible();
  await page.getByRole('button', { name: 'skip rest' }).click();

  // Set 2 starts from the weight just logged. Two reps short. Same button; it just goes into the report.
  await page.getByRole('button', { name: 'decrease reps' }).click();
  await page.getByRole('button', { name: 'decrease reps' }).click();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('button', { name: 'set 2' })).toContainText('65 lb / side × 10');

  // Set 3 at goal.
  await page.getByRole('button', { name: '✓ set complete' }).click();

  await expect(page.getByText('all sets logged')).toBeVisible();
  const set1 = page.getByRole('button', { name: 'set 1' });
  const set2 = page.getByRole('button', { name: 'set 2' });
  await expect(set1).toContainText('65 lb / side × 12');
  await expect(set1).toHaveClass(/border-hit/);
  await expect(set2).toContainText('65 lb / side × 10');
  await expect(set2).toHaveClass(/border-miss/);

  // The workout doesn't end on its own: add a fourth set.
  await page.getByRole('button', { name: '+ add set' }).click();
  await expect(page.getByRole('region', { name: 'set 4 logger' })).toBeVisible();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('button', { name: 'set 4' })).toContainText('65 lb / side × 12');

  // The workout survives a reload.
  await page.reload();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  const squatCard = page.getByRole('button', { name: /dumbbell back squat/ });
  await expect(squatCard.locator('span.bg-hit')).toHaveCount(3);
  await expect(squatCard.locator('span.bg-miss')).toHaveCount(1);

  // An exercise that isn't in the plan, just this once.
  await page.getByRole('button', { name: '+ add exercise' }).click();
  await page.getByRole('dialog', { name: 'add exercise' }).getByLabel('name').fill('curl');
  await page.getByRole('button', { name: 'add to workout' }).click();
  await expect(page.getByRole('heading', { name: 'curl' })).toBeVisible();
  await page.getByRole('button', { name: 'increase weight' }).click();
  await page.getByRole('button', { name: 'increase reps' }).click();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('button', { name: 'set 1' })).toContainText('5 lb × 1');
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await expect(page.getByRole('button', { name: /^curl/ })).toBeVisible();

  // End early: the rest is skipped, and today's date gets a mark.
  await page.getByRole('button', { name: 'end workout' }).click();
  await expect(page.getByRole('status')).toContainText('workout done');
  await expect(page.getByRole('button', { name: /^strength a.*done/ })).toBeVisible();
  await expect(page.getByLabel('1 workout', { exact: true })).toBeVisible();

  // The report counts every set so far.
  await page.getByRole('button', { name: 'report' }).click();
  await expect(page.getByText(/5 of \d+ sets done/)).toBeVisible();
  await expect(page.getByText('in progress, week 1 of 6')).toBeVisible();

  // The calendar tab shows it too.
  await page.getByRole('button', { name: 'calendar', exact: true }).click();
  await expect(page.getByText('1 workout this month')).toBeVisible();

  // The progress tab: this week's totals, and each exercise's history and records.
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(page.getByRole('region', { name: 'this week' })).toContainText('workouts1');
  await expect(page.getByRole('img', { name: 'workouts per week, last 12 weeks' })).toBeVisible();
  await page.getByRole('button', { name: /dumbbell back squat.*top 65 lb × 12/ }).click();
  await expect(page.getByRole('img', { name: /dumbbell back squat: est\. 1RM per session/ })).toBeVisible();
  await expect(page.getByText('personal records')).toBeVisible();
  await expect(page.getByText('65 lb × 12, 65 lb × 10, 65 lb × 12, 65 lb × 12')).toBeVisible();
  const download = page.waitForEvent('download');
  await page.getByRole('button', { name: 'back', exact: true }).click();

  // Sets per muscle this week, from the library. "curl" alone isn't a library exercise (it was
  // suggested to the shared library, but without muscles).
  const muscles = page.getByRole('region', { name: 'sets per muscle' });
  await expect(muscles.getByRole('button', { name: 'quads: 4 sets, last trained today', exact: true })).toBeVisible();
  await expect(muscles.getByRole('button', { name: 'glutes: 4 sets, last trained today', exact: true })).toBeVisible();
  await expect(muscles).toContainText("1 set not counted, as the library doesn't know what curl works.");
  await page.getByRole('button', { name: 'export every set (csv)' }).click();
  expect((await download).suggestedFilename()).toMatch(/^workout-sets-\d{4}-\d{2}-\d{2}\.csv$/);

  // Deleting the account takes you back to the sign-in page.
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'delete account' }).click();
  const confirmBox = page.getByLabel('type "delete" to confirm');
  await confirmBox.fill('delete');
  await page.getByRole('button', { name: 'delete my account' }).click();
  await expect(page.getByRole('heading', { name: 'workout guy' })).toBeVisible();
});
