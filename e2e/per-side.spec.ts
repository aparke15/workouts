import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('dumbbells and one-sided exercises say "/ side" when writing and logging them', async ({ page }) => {
  await signIn(page, uniqueEmail('sides'));
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();

  // Writing: a one-legged exercise, guessed from its name, and a choice that overrides the guess.
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'edit program' }).click();
  await page.getByRole('button', { name: /^strength a/ }).click();
  await page.getByRole('button', { name: '+ add exercise' }).click();
  const add = page.getByRole('dialog', { name: 'add exercise' });
  await add.getByLabel('name').fill('dumbbell split squat');
  const sides = add.getByRole('group', { name: 'per side' });
  await expect(sides.getByRole('checkbox', { name: /weight is per side/ })).toBeChecked();
  await expect(sides.getByRole('checkbox', { name: /reps are per side/ })).toBeChecked();
  await expect(sides).toContainText('guessed from the name');
  // Held with one dumbbell, goblet style: the weight is the weight.
  await sides.getByRole('checkbox', { name: /weight is per side/ }).uncheck();
  await expect(sides).not.toContainText('guessed from the name');
  await add.getByLabel('start weight', { exact: true }).fill('30');
  await add.getByRole('button', { name: 'add exercise' }).click();
  const row = page.getByRole('button', { name: /^dumbbell split squat/ });
  await expect(row).toContainText('/ side');
  await expect(row).toContainText('@30 lb ·');
  // The template's dumbbell squat has no weight yet, and its reps are both legs at once.
  await expect(page.getByRole('button', { name: /^dumbbell back squat/ })).not.toContainText('/ side');
  await page.keyboard.press('Escape');
  await page.goto('/#/');

  // Logging: the steppers say what's per side.
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(page.getByText('weight (lb / side)')).toBeVisible();
  await expect(page.getByText('reps (per side)')).toHaveCount(0);
  await page.getByRole('button', { name: 'back' }).click();
  await page.getByRole('button', { name: /dumbbell split squat/ }).click();
  await expect(page.getByText('goal 30 lb × 12 / side').first()).toBeVisible();
  await expect(page.getByText('reps (per side)')).toBeVisible();
});
