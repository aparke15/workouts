import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('finding a program template that fits, looking inside, and setting a start weight', async ({ page }) => {
  await signIn(page, uniqueEmail('picker'));
  await page.getByRole('button', { name: 'create a program' }).click();
  await page.getByRole('radio', { name: 'from a template' }).click();
  const filters = page.getByRole('group', { name: 'filter templates' });
  const strength = page.getByRole('region', { name: 'strength', exact: true });

  // Filters narrow what's shown; a section with nothing left goes away.
  await filters.getByRole('button', { name: '4 days' }).click();
  await expect(strength.getByRole('listitem')).toHaveCount(1);
  await expect(strength).toContainText('upper/lower, 4 days');
  await expect(page.getByRole('region', { name: 'cardio', exact: true })).toHaveCount(0);
  await filters.getByRole('button', { name: 'dumbbells' }).click();
  await expect(page.getByText('no templates match')).toBeVisible();
  await page.getByRole('button', { name: 'clear filters' }).click();
  await filters.getByRole('button', { name: 'dumbbells' }).click();
  await expect(strength.getByRole('listitem')).toHaveCount(3);

  // What's in it, and picking it from there.
  await page.getByRole('button', { name: "what's in dumbbells at home, 3 days" }).click();
  const sheet = page.getByRole('dialog', { name: 'dumbbells at home, 3 days' });
  await expect(sheet.getByRole('region', { name: 'home a' })).toContainText('goblet squat3 × 8-12 · double progression, +5 lb · rest 1:30');
  await sheet.getByRole('button', { name: 'use this template' }).click();
  await expect(page.getByLabel('name', { exact: true })).toHaveValue('dumbbells at home, 3 days');

  // A pick the filters hide can't be used until it shows again.
  await filters.getByRole('button', { name: 'dumbbells' }).click();
  await filters.getByRole('button', { name: '4 days' }).click();
  await expect(page.getByRole('button', { name: 'next: edit program' })).toBeDisabled();
  await filters.getByRole('button', { name: '4 days' }).click();

  // Going back from the start weights makes nothing, and keeps the pick and the name.
  await page.getByLabel('name', { exact: true }).fill('my winter block');
  await page.getByRole('button', { name: 'next: start weights' }).click();
  await expect(page.getByRole('heading', { name: 'start weights' })).toBeVisible();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await expect(page.getByRole('button', { name: /^dumbbells at home, 3 days/ })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByLabel('name', { exact: true })).toHaveValue('my winter block');
  await expect(page.getByRole('region', { name: 'not created yet' })).toHaveCount(0);

  await page.getByRole('button', { name: 'next: start weights' }).click();
  await page.getByLabel('goblet squat start weight').fill('25');
  await page.getByRole('button', { name: 'next: edit program' }).click();
  await page.getByRole('region', { name: 'create program' }).getByRole('button', { name: 'create program' }).click();
  // The editor has a button for home a too, and stays up until the program is saved.
  await expect(page.getByText('on week 1 of 8')).toBeVisible();
  await page.getByRole('button', { name: /^home a/ }).click();
  await expect(page.getByRole('main')).toContainText('25 lb × 12');
});

test('a mobility template has no start weights, reads as mobility, and runs next to a strength program', async ({ page }) => {
  await signIn(page, uniqueEmail('mover'));
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await page.getByRole('button', { name: '+ new program' }).click();
  await page.getByRole('radio', { name: 'from a template' }).click();
  await page.getByRole('button', { name: /^mobility, 3 days/ }).click();
  await page.getByRole('button', { name: 'next: edit program' }).click();
  await expect(page.getByText('new mobility program · not created yet')).toBeVisible();
  await expect(page.getByRole('button', { name: /^hips and legs/ })).toContainText('mobility · 6 exercises');
  await page.getByRole('region', { name: 'create program' }).getByRole('button', { name: 'create program' }).click();
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await expect(page.getByText('on week 1 of 4')).toBeVisible();
});

test('starting a workout template as a one-off', async ({ page }) => {
  await signIn(page, uniqueEmail('traveller'));
  await page.getByRole('button', { name: '＋ one-off' }).click();
  await page.getByRole('button', { name: 'pick a workout template' }).click();
  await expect(page.getByRole('heading', { name: 'workout templates' })).toBeVisible();
  await page.getByRole('group', { name: 'filter workouts' }).getByRole('button', { name: 'no equipment' }).click();
  await expect(page.getByRole('button', { name: /^lower body/ })).toHaveCount(0);
  await page.getByRole('button', { name: /^hotel room/ }).click();
  const sheet = page.getByRole('dialog', { name: 'hotel room' });
  await expect(sheet).toContainText('no equipment needed');
  await expect(sheet.getByText('superset', { exact: true })).toHaveCount(3);
  await sheet.getByRole('button', { name: '▶ start workout' }).click();

  await expect(page.getByRole('timer', { name: 'workout timer' })).toBeVisible();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('hotel room');
  // Its screen can be opened during a workout, but doesn't start another over it.
  await page.goto('/#/workout-templates');
  await page.getByRole('button', { name: /^core/ }).click();
  await expect(page.getByRole('dialog', { name: 'core' })).toContainText('a workout is in progress');
  await page.getByRole('button', { name: 'go to the workout' }).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('hotel room');

  await page.getByRole('button', { name: /push-up/ }).click();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('status')).toBeVisible();
  await page.goto('/#/today');
  await page.getByRole('button', { name: 'end workout' }).click();
  await expect(page.getByLabel('1 workout', { exact: true })).toBeVisible();
  // It can be done again like any one-off.
  await page.getByRole('button', { name: '＋ one-off' }).click();
  await expect(page.getByRole('radio', { name: /^same as hotel room/ })).toBeVisible();
});

test('a jump program needs no start weights, and its first session shows the jumps and how to do them', async ({ page }) => {
  await signIn(page, uniqueEmail('jumper'));
  await page.getByRole('button', { name: 'create a program' }).click();
  await page.getByRole('radio', { name: 'from a template' }).click();
  await page.getByRole('button', { name: "what's in jump up and out, 2 days" }).click();
  const sheet = page.getByRole('dialog', { name: 'jump up and out, 2 days' });
  await expect(sheet).toContainText('low, sturdy box');
  await expect(sheet).toContainText('you need: plyo box');
  await expect(sheet).toContainText('leave two or three days between sessions');
  await expect(sheet.getByRole('region', { name: 'up', exact: true })).toContainText('depth jump3 × 2-3 · rest 3m');
  await expect(sheet.getByRole('region', { name: 'out', exact: true })).toContainText('single-leg hop and stick2 × 3-4 / side · rest 1:30');
  await sheet.getByRole('button', { name: 'use this template' }).click();
  await page.getByRole('button', { name: 'next: edit program' }).click();
  const create = page.getByRole('region', { name: 'create program' });
  await create.getByRole('button', { name: 'create program' }).click();
  await expect(create).toHaveCount(0);
  await startWorkout(page, 'up');
  await expect(page.getByRole('main')).toContainText('warm up first.');
  await expect(page.getByRole('main')).toContainText('depth jump');
});

test('starting a throwing workout shows each side, and the ball has no weight goal', async ({ page }) => {
  await signIn(page, uniqueEmail('thrower'));
  await page.getByRole('button', { name: '＋ one-off' }).click();
  await page.getByRole('button', { name: 'pick a workout template' }).click();
  await page.getByRole('button', { name: /^throw and push/ }).click();
  const sheet = page.getByRole('dialog', { name: 'throw and push' });
  await expect(sheet).toContainText('medicine ball shot put2 × 3-5 / side · rest 1:30');
  await sheet.getByRole('button', { name: '▶ start workout' }).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('throw and push');
  await page.getByRole('button', { name: /medicine ball shot put/ }).click();
  await expect(page.getByRole('main')).toContainText('goal 5 reps / side');
});
