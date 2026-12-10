import { readFile } from 'node:fs/promises';
import type { Page } from '@playwright/test';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

/** A new account with the template program, its first workout started. */
async function started(page: Page) {
  await signIn(page, uniqueEmail('lifter'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
}

const logger = (page: Page, n: number) => page.getByRole('region', { name: `set ${n} logger` });
/** A set's row, whatever its type: "set 3" or "set 3, drop set" (not the open set's "set 3, change type"). */
const row = (page: Page, n: number) => page.getByRole('button', { name: new RegExp(`^set ${n}(, (?!change type).*)?$`) });
const typeButton = (page: Page, n: number) => logger(page, n).getByRole('button', { name: /change type$/ });

/** Counts taps from now on. */
async function countTaps(page: Page): Promise<() => Promise<number>> {
  await page.evaluate(() => {
    const w = window as unknown as { taps: number };
    w.taps = 0;
    document.addEventListener('click', () => w.taps++, true);
  });
  return () => page.evaluate(() => (window as unknown as { taps: number }).taps);
}

test('the hit path is unchanged: ✓ logs plain sets, with no type in the CSV', async ({ page }) => {
  await started(page);
  const taps = await countTaps(page);
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('65');
  const typing = await taps(); // Templates have no start weight: typing one isn't a tap.
  expect(typing).toBe(1);
  for (const n of [1, 2, 3]) {
    await logger(page, n).getByRole('button', { name: '✓ set complete' }).click();
    await expect(row(page, n)).toHaveClass(/border-hit/);
    // Open the exercise, then one ✓ per set.
    expect(await taps()).toBe(1 + n);
    await expect(row(page, n)).toHaveAccessibleName(`set ${n}`);
  }

  await page.getByRole('button', { name: 'progress', exact: true }).click();
  const download = page.waitForEvent('download');
  await page.getByRole('button', { name: 'export every set (csv)' }).click();
  const csv = (await readFile((await (await download).path())!, 'utf8')).trim().split('\r\n');
  expect(csv[0]).toMatch(/,note,type$/);
  expect(csv.slice(1)).toHaveLength(3);
  for (const line of csv.slice(1)) expect(line).toMatch(/,$/);
});

test('a trainer plans an AMRAP last set; a lifter tags a warm-up, and next week still goes up', async ({ page }) => {
  await started(page);
  await page.getByRole('button', { name: /overhead press/ }).click();

  // The trainer's side: a start weight, and the last set of every week as many reps as possible.
  await page.getByRole('button', { name: 'edit exercise / goals' }).click();
  await page.getByRole('button', { name: 'edit', exact: true }).click();
  const form = page.getByRole('dialog', { name: 'edit overhead press' });
  await form.getByLabel('start weight', { exact: true }).fill('100');
  await form.getByRole('radiogroup', { name: 'last set' }).getByRole('radio', { name: 'AMRAP' }).click();
  await expect(form).toContainText('goal reps are the minimum');
  await form.getByRole('button', { name: 'save' }).click();
  await expect(page.getByText('· last set AMRAP')).toBeVisible();
  await expect(page.getByRole('img', { name: 'as many reps as possible' })).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();

  // Set 1, tagged a warm-up through its label: greyed with a W, neither hit nor missed.
  await page.getByRole('button', { name: /overhead press/ }).click();
  await typeButton(page, 1).click();
  await page.getByRole('dialog', { name: 'set 1 is a…' }).getByRole('button', { name: /warm-up/ }).click();
  await expect(typeButton(page, 1)).toHaveText(/set 1· warm-up/);
  await page.getByLabel('weight', { exact: true }).fill('50');
  await logger(page, 1).getByRole('button', { name: '✓ set complete' }).click();
  await expect(row(page, 1)).toHaveAccessibleName('set 1, warm-up set');
  await expect(row(page, 1)).toContainText('W');
  await expect(row(page, 1)).not.toHaveClass(/border-(hit|miss)/);

  // Set 2 at the goal; set 3 is the planned AMRAP: "× 12+", and 15 reps reads as the AMRAP it was.
  await page.getByLabel('weight', { exact: true }).fill('100');
  await logger(page, 2).getByRole('button', { name: '✓ set complete' }).click();
  await expect(logger(page, 3)).toContainText('goal 100 lb × 12+');
  await expect(typeButton(page, 3)).toHaveText(/set 3· AMRAP/);
  for (let i = 0; i < 3; i++) await page.getByRole('button', { name: 'increase reps' }).click();
  await logger(page, 3).getByRole('button', { name: '✓ set complete' }).click();
  await expect(row(page, 3)).toContainText('100 lb × 15');
  await expect(row(page, 3)).toContainText('goal 12+');
  await expect(row(page, 3)).toHaveClass(/border-hit/);

  // The warm-up doesn't stop next week's bump.
  await page.getByRole('button', { name: 'edit exercise / goals' }).click();
  await page.getByRole('tab', { name: '2' }).click();
  await expect(page.getByRole('button', { name: /^set 1/ }).first()).toContainText('105 lb × 12');
  await expect(page.getByRole('button', { name: /^set 3/ }).first()).toContainText('105 lb × 12+');

  // History marks the types, warm-ups first.
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await page.getByRole('button', { name: /overhead press.*top 100 lb × 15/ }).click();
  await expect(page.getByText('W 50 lb × 12, 100 lb × 12, 100 lb × 15+')).toBeVisible();
});

test('"+ drop set" after the last set: no rest, about 80% of the weight, tagged drop, and still one after an export and import', async ({ page, browser }) => {
  await started(page);
  await page.getByRole('button', { name: /romanian deadlift/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('100');
  for (const n of [1, 2, 3]) await logger(page, n).getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByText('all sets logged')).toBeVisible();
  await expect(page.getByRole('timer', { name: 'rest timer' })).toBeVisible();

  await page.getByRole('button', { name: '+ drop set' }).click();
  await expect(page.getByRole('timer', { name: 'rest timer' })).toHaveCount(0);
  await expect(logger(page, 4)).toContainText('drop · ~80');
  await expect(typeButton(page, 4)).toHaveText(/set 4· drop/);
  await expect(page.getByLabel('weight', { exact: true })).toHaveValue('80');
  await logger(page, 4).getByRole('button', { name: '✓ set complete' }).click();
  await expect(row(page, 4)).toHaveAccessibleName('set 4, drop set');
  await expect(row(page, 4)).toContainText('D');
  await expect(row(page, 4)).toContainText('80 lb × 12');
  await expect(row(page, 4)).not.toHaveClass(/border-(hit|miss)/);

  // Back in the workout, the drop set's dot isn't a miss.
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  const card = page.getByRole('button', { name: /romanian deadlift/ });
  await expect(card.locator('span.bg-hit')).toHaveCount(3);
  await expect(card.locator('span.bg-dim')).toHaveCount(1);
  await expect(card.locator('span.bg-miss')).toHaveCount(0);

  // Out to a file and into another account: the badge comes along.
  await page.getByRole('button', { name: 'end workout' }).click();
  await page.getByRole('button', { name: 'program options' }).click();
  const download = page.waitForEvent('download');
  await page.getByRole('button', { name: 'export json' }).click();
  const file = await readFile((await (await download).path())!);
  const other = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await signIn(other, uniqueEmail('importer'));
  await other.getByLabel('import file').setInputFiles({ name: 'block.json', mimeType: 'application/json', buffer: file });
  await expect(other.getByRole('status')).toContainText('imported');
  await other.getByRole('button', { name: /^strength \+ cardio/ }).click();
  await other.getByRole('button', { name: /^strength a/ }).click();
  await other.getByRole('button', { name: /^romanian deadlift/ }).click();
  await expect(other.getByRole('button', { name: /^set 4/ }).getByRole('img', { name: 'drop set' })).toBeVisible();
  await expect(other.getByRole('button', { name: /^set 3/ }).getByRole('img')).toHaveCount(0);
});
