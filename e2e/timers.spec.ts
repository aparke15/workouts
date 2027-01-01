import type { Locator } from '@playwright/test';
import { contrast } from '../src/domain/theme';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

// The page's clock is Playwright's, so a timer can be run to the end in moments.

test('a quick tabata with a get-ready countdown, then saved; a HIIT timer built from blocks', async ({ page }) => {
  await page.clock.install();
  await signIn(page, uniqueEmail('hiit'));

  // The countdown is an account setting (on the timers screen too).
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('radiogroup', { name: 'get-ready countdown' }).getByRole('radio', { name: '3s' }).click();

  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: '⏱ timers' }).click();
  await expect(page.getByRole('radiogroup', { name: 'get-ready countdown' }).getByRole('radio', { name: '3s' })).toHaveAttribute('aria-checked', 'true');
  await page.getByRole('button', { name: /^tabata/ }).click();
  await page.getByLabel('block 1 rounds').fill('2');
  await page.getByRole('button', { name: '▶ start' }).click();

  const run = page.getByRole('dialog', { name: 'tabata 20/10 × 2 timer' });
  await expect(run.getByRole('timer')).toHaveAccessibleName('get ready');
  await page.clock.fastForward(3_000);
  await expect(run.getByRole('timer')).toHaveAccessibleName('work');
  await expect(run).toContainText('round 1 of 2');
  await expect(run).toContainText('next: rest 0:10');
  // Paused, time stands still.
  await run.getByRole('button', { name: '❚❚ pause' }).click();
  await page.clock.fastForward(60_000);
  await expect(run).toContainText('paused');
  await run.getByRole('button', { name: '▶ resume' }).click();
  await page.clock.fastForward(20_000);
  await expect(run.getByRole('timer')).toHaveAccessibleName('rest');
  // Skipping the rest goes straight to round 2.
  await run.getByRole('button', { name: 'skip ›' }).click();
  await expect(run.getByRole('timer')).toHaveAccessibleName('work');
  await expect(run).toContainText('round 2 of 2');
  await page.clock.fastForward(20_000);
  await expect(run).toContainText('done 🎉');
  await run.getByRole('button', { name: 'done' }).click();

  // Saved under a name, it's there to start again (and follows the account).
  await page.getByLabel('name (to save it)').fill('two tabatas');
  await page.getByRole('button', { name: 'save', exact: true }).click();
  await expect(page.getByRole('status')).toContainText('two tabatas saved');
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await expect(page.getByRole('button', { name: 'edit two tabatas' })).toContainText('tabata 20/10 × 2');

  // A HIIT timer: work and rest blocks, three times through, plus an AMRAP to finish.
  await page.getByRole('button', { name: '+ build a HIIT timer' }).click();
  await page.getByLabel('block 1 name').fill('burpees');
  await page.getByRole('button', { name: '+ AMRAP' }).click();
  await expect(page.getByRole('list', { name: 'blocks' }).getByRole('listitem')).toHaveCount(5);
  await page.getByLabel('block 5 time').fill('2:00');
  await page.getByLabel('name (to save it)').fill('finisher');
  await page.getByRole('button', { name: 'save', exact: true }).click();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await expect(page.getByRole('button', { name: 'edit finisher' })).toContainText('5 blocks × 3');

  await page.getByRole('button', { name: 'start finisher' }).click();
  const hiit = page.getByRole('dialog', { name: 'finisher timer' });
  await page.clock.fastForward(3_000);
  await expect(hiit.getByRole('timer')).toHaveAccessibleName('work, burpees');
  await expect(hiit).toContainText('set 1 of 3');
  // Ended early, on purpose: it asks twice.
  await hiit.getByRole('button', { name: 'end' }).click();
  await hiit.getByRole('button', { name: 'tap to end' }).click();
  await expect(hiit).toContainText('ended');
  await hiit.getByRole('button', { name: 'done' }).click();
  await expect(page.getByRole('heading', { name: 'timers', exact: true })).toBeVisible();
});

test('an AMRAP in a workout: rounds counted on the timer are logged with the set', async ({ page }) => {
  await signIn(page, uniqueEmail('amrap'));
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('radiogroup', { name: 'get-ready countdown' }).getByRole('radio', { name: 'off' }).click();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await startWorkout(page, 'strength a');

  // A timer as an exercise: an 8-minute AMRAP.
  await page.getByRole('button', { name: '+ add exercise' }).click();
  const add = page.getByRole('dialog', { name: 'add exercise' });
  await add.getByLabel('name').fill('kettlebell amrap');
  await add.getByRole('radio', { name: 'timer' }).click();
  await add.getByRole('button', { name: '+ AMRAP' }).click();
  await add.getByRole('button', { name: 'remove block 1' }).click();
  await add.getByLabel('block 1 time').fill('8:00');
  await add.getByRole('button', { name: 'add to workout' }).click();
  await expect(page.getByRole('heading', { name: 'kettlebell amrap' })).toBeVisible();
  await expect(page.getByText('AMRAP 8 min').first()).toBeVisible();

  await page.clock.install();
  await page.getByRole('button', { name: '▶ start timer' }).click();
  const run = page.getByRole('dialog', { name: 'kettlebell amrap timer' });
  await expect(run.getByRole('timer')).toHaveAccessibleName('AMRAP');
  for (let i = 0; i < 4; i++) await run.getByRole('button', { name: /\+1 round/ }).click();
  await run.getByRole('button', { name: 'one round less' }).click();
  await page.clock.fastForward(8 * 60_000);
  await expect(run).toContainText('3 rounds');
  await run.getByRole('button', { name: 'log it' }).click();

  // The rounds came across; add the extra reps by hand and log it.
  await expect(page.getByLabel('rounds', { exact: true })).toHaveValue('3');
  await page.getByRole('button', { name: 'increase extra reps' }).click();
  await page.getByRole('button', { name: 'increase extra reps' }).click();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('button', { name: 'set 1' })).toContainText('3 rounds + 2');

  // Progress shows it as rounds.
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(page.getByRole('button', { name: /kettlebell amrap/ })).toContainText('best 3 rounds + 2');
});

/** How well an element's text stands out from what's painted behind it, as WCAG measures it. */
async function contrastOf(text: Locator): Promise<number> {
  const [ink, back] = await text.evaluate((el) => {
    const pen = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!;
    const paint = (color: string) => {
      pen.clearRect(0, 0, 1, 1);
      pen.fillStyle = color;
      pen.fillRect(0, 0, 1, 1);
      return [...pen.getImageData(0, 0, 1, 1).data];
    };
    const hex = (c: number[]) => `#${c.slice(0, 3).map((n) => n.toString(16).padStart(2, '0')).join('')}`;
    let behind: Element = el;
    while (paint(getComputedStyle(behind).backgroundColor)[3] === 0 && behind.parentElement) behind = behind.parentElement;
    return [hex(paint(getComputedStyle(el).color)), hex(paint(getComputedStyle(behind).backgroundColor))];
  });
  return contrast(ink!, back!);
}

test('the hold timer and the red buttons can be read', async ({ page }) => {
  await signIn(page, uniqueEmail('hold'));
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('radiogroup', { name: 'get-ready countdown' }).getByRole('radio', { name: '3s' }).click();
  expect.soft(await contrastOf(page.getByRole('button', { name: 'sign out' }))).toBeGreaterThanOrEqual(4.5);

  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /plank/ }).click();
  await page.clock.install();
  await page.getByRole('button', { name: '▶ start timer' }).click();
  expect.soft(await contrastOf(page.getByText('get ready', { exact: true }))).toBeGreaterThanOrEqual(4.5);
  await page.clock.fastForward(3_000);
  expect.soft(await contrastOf(page.getByText('tap to stop', { exact: true }))).toBeGreaterThanOrEqual(4.5);
});
