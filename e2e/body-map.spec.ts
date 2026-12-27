import type { Locator, Page } from '@playwright/test';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

/** A new account with the template program and 3 sets of its dumbbell back squat logged, on the progress tab. */
async function squatWeek(page: Page) {
  await signIn(page, uniqueEmail('lifter'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('65');
  for (const n of [1, 2, 3]) {
    await page.getByRole('region', { name: `set ${n} logger` }).getByRole('button', { name: '✓ set complete' }).click();
    await expect(page.getByRole('button', { name: `set ${n}` })).toBeVisible();
  }
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: 'end workout' }).click();
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  const muscles = page.getByRole('region', { name: 'sets per muscle' });
  await muscles.scrollIntoViewIfNeeded();
  return muscles;
}

/** The figures (the rows in the list under them have close-ups of the same shapes). */
const figures = (muscles: Locator) => muscles.getByRole('img', { name: /^body map/ });

/** Settings: the theme sheet, to pick one of the light or dark ones; then back to progress. */
async function useTheme(page: Page, from: string, scheme: 'light' | 'dark', to: string) {
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('region', { name: 'settings' }).getByRole('button', { name: `theme: ${from}. change it` }).click();
  const themes = page.getByRole('dialog', { name: 'theme' });
  await themes.getByRole('radio', { name: new RegExp(`^${scheme}`) }).click();
  await themes.getByRole('button', { name: `${to} theme` }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', to);
  await themes.getByRole('button', { name: 'done' }).click();
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(figures(page.getByRole('region', { name: 'sets per muscle' }))).toBeVisible();
}

/**
 * A real tap at a shape's own point (its data-at, on the 100 by 200 grid), or at its mirror image.
 * locator.click() aims at the middle of the shape's box, which can be outside a bent shape.
 */
async function tapShape(page: Page, muscles: Locator, shape: string, mirrored = false) {
  const g = figures(muscles).locator(`[data-shape="${shape}"]`);
  const svg = figures(muscles).locator('svg').filter({ has: page.locator(`[data-shape="${shape}"]`) });
  const [x, y] = (await g.getAttribute('data-at'))!.split(',').map(Number) as [number, number];
  await tapGrid(page, svg, mirrored ? 100 - x : x, y);
}

async function tapGrid(page: Page, svg: Locator, x: number, y: number) {
  // Mid-screen, clear of the bars that stay on it.
  await svg.evaluate((el) => el.scrollIntoView({ block: 'center' }));
  const box = (await svg.boundingBox())!;
  await page.mouse.click(box.x + (x / 100) * box.width, box.y + (y / 200) * box.height);
}

const shapesOf = (muscles: Locator, muscle: string) => figures(muscles).locator(`[data-muscle="${muscle}"]`);
/** The picked muscle's outline, which is drawn only on a picked muscle. */
const outlines = (muscles: Locator) => muscles.locator('path[stroke="var(--color-ink)"]');

test('the body map: tap a muscle on the figure, its row or its chip to read it', async ({ page }) => {
  test.setTimeout(90_000);
  const muscles = await squatWeek(page);
  const readout = muscles.locator('p[aria-live="polite"]');
  const row = (name: string) => muscles.getByRole('button', { name, exact: true });
  const chip = (name: string) => muscles.getByRole('group', { name: 'no sets' }).getByRole('button', { name, exact: true });

  // 3 sets of the squat: quads and glutes 3 and adductors 1.5, all band 1. The chest has none.
  for (const m of ['quads', 'glutes', 'adductors']) for (const g of await shapesOf(muscles, m).all()) await expect(g).toHaveAttribute('data-band', '1');
  for (const g of await shapesOf(muscles, 'chest').all()) await expect(g).toHaveAttribute('data-band', '0');
  await expect(readout).toHaveText('most: glutes, quads · 3 sets');
  await expect(row('quads: 3 sets, last trained today')).toHaveAttribute('aria-pressed', 'false');
  await expect(chip('chest not yet')).toHaveAttribute('aria-pressed', 'false');
  await expect(outlines(muscles)).toHaveCount(0);
  // Every "no sets" chip stays at least 44px tall at 390px wide.
  for (const btn of await muscles.getByRole('group', { name: 'no sets' }).getByRole('button').all()) {
    expect((await btn.boundingBox())!.height).toBeGreaterThanOrEqual(44);
  }

  // A tap on a quad picks it, and the figure, the readout and the row say so. Tapping its row clears it.
  await tapShape(page, muscles, 'quads-outer');
  await expect(readout).toHaveText('quads · 3 sets · today · dumbbell back squat');
  await expect(row('quads: 3 sets, last trained today')).toHaveAttribute('aria-pressed', 'true');
  await expect(outlines(muscles)).toHaveCount(4);
  await row('quads: 3 sets, last trained today').click();
  await expect(readout).toHaveText('most: glutes, quads · 3 sets');
  await expect(row('quads: 3 sets, last trained today')).toHaveAttribute('aria-pressed', 'false');
  await expect(outlines(muscles)).toHaveCount(0);

  // The other side of the same shape picks the same muscle, and tapping a picked muscle again clears it.
  await tapShape(page, muscles, 'quads-outer', true);
  await expect(readout).toHaveText('quads · 3 sets · today · dumbbell back squat');
  await tapShape(page, muscles, 'quads-inner');
  await expect(readout).toHaveText('most: glutes, quads · 3 sets');

  // A muscle with no sets, from the back of the figure, mirrored: its chip is pressed.
  await tapShape(page, muscles, 'hamstrings-outer', true);
  await expect(readout).toHaveText('hamstrings · 0 sets · not yet');
  await expect(chip('hamstrings not yet')).toHaveAttribute('aria-pressed', 'true');
  await expect(row('quads: 3 sets, last trained today')).toHaveAttribute('aria-pressed', 'false');
  await expect(outlines(muscles)).toHaveCount(4);
  // The empty space around the body clears it, and so does the head: nothing there is a muscle.
  await tapGrid(page, figures(muscles).locator('svg').nth(1), 5, 100);
  await expect(readout).toHaveText('most: glutes, quads · 3 sets');
  await tapShape(page, muscles, 'hamstrings-outer');
  await expect(readout).toHaveText('hamstrings · 0 sets · not yet');
  await tapGrid(page, figures(muscles).locator('svg').nth(1), 50, 14);
  await expect(readout).toHaveText('most: glutes, quads · 3 sets');
  await expect(chip('hamstrings not yet')).toHaveAttribute('aria-pressed', 'false');

  // Without a pointer: a chip and a row pick by keyboard, and pressing again clears.
  await chip('hamstrings not yet').focus();
  await page.keyboard.press('Enter');
  await expect(readout).toHaveText('hamstrings · 0 sets · not yet');
  await expect(chip('hamstrings not yet')).toHaveAttribute('aria-pressed', 'true');
  await expect(outlines(muscles)).not.toHaveCount(0);
  await page.keyboard.press('Space');
  await expect(readout).toHaveText('most: glutes, quads · 3 sets');
  await row('adductors: 1.5 sets, last trained today').focus();
  await page.keyboard.press('Enter');
  await expect(readout).toHaveText('adductors · 1.5 sets · today · dumbbell back squat');
  await expect(row('adductors: 1.5 sets, last trained today')).toHaveAttribute('aria-pressed', 'true');
  // Picking another moves the pick.
  await chip('chest not yet').click();
  await expect(readout).toHaveText('chest · 0 sets · not yet');
  await expect(row('adductors: 1.5 sets, last trained today')).toHaveAttribute('aria-pressed', 'false');
  await expect(chip('chest not yet')).toHaveAttribute('aria-pressed', 'true');

  // Another week has its own sets, the pick doesn't follow, and last-trained is hidden.
  await muscles.getByRole('button', { name: 'earlier week' }).click();
  await expect(readout).toHaveText('no sets last week yet');
  for (const g of await figures(muscles).locator('[data-muscle]').all()) await expect(g).toHaveAttribute('data-band', '0');
  await expect(outlines(muscles)).toHaveCount(0);
  await expect(chip('chest')).toHaveAttribute('aria-pressed', 'false');
  // With no sets at all, every muscle is still a chip, under the message.
  await expect(muscles).toContainText('no sets last week yet.');
  await expect(muscles.getByRole('group', { name: 'no sets' }).getByRole('button')).toHaveCount(19);
  await chip('quads').click();
  await expect(readout).toHaveText('quads · 0 sets');
  // Nor is an old pick back when you return.
  await muscles.getByRole('button', { name: 'later week' }).click();
  await expect(readout).toHaveText('most: glutes, quads · 3 sets');
});

test('a tap inside any muscle picks it, and one just outside picks the small muscle it missed', async ({ page }) => {
  test.setTimeout(90_000);
  const muscles = await squatWeek(page);
  const readout = muscles.locator('p[aria-live="polite"]');
  // Whatever is on top at a point is what a tap there lands on.
  const at = (view: number, x: number, y: number) =>
    figures(muscles).locator('svg').nth(view).evaluate((svg, [gx, gy]) => {
      svg.scrollIntoView({ block: 'center' });
      const box = svg.getBoundingClientRect();
      const el = document.elementFromPoint(box.x + (gx! / 100) * box.width, box.y + (gy! / 200) * box.height);
      // With no muscle there, say what is: it shows in the failure.
      return el?.closest('[data-pick]')?.getAttribute('data-pick') ?? `no muscle, but ${el ? `<${el.tagName.toLowerCase()} class="${el.getAttribute('class') ?? ''}">` : 'a point off the screen'}`;
    }, [x, y]);
  const shapes = await figures(muscles).locator('[data-shape]').evaluateAll((els) =>
    els.map((e) => ({ id: e.getAttribute('data-shape')!, muscle: e.getAttribute('data-muscle')!, at: e.getAttribute('data-at')!.split(',').map(Number), view: e.closest('svg')!.parentElement!.textContent === 'back' ? 1 : 0 })),
  );
  expect(shapes).toHaveLength(30);
  // Polled: a single reading of a page that is still settling has come back empty (1 run in 10).
  const picks = (view: number, x: number, y: number, what: string) => expect.poll(() => at(view, x, y), { message: what, timeout: 5_000 });
  for (const s of shapes) {
    await picks(s.view, s.at[0]!, s.at[1]!, s.id).toBe(s.muscle);
    await picks(s.view, 100 - s.at[0]!, s.at[1]!, `${s.id}, mirrored`).toBe(s.muscle);
  }
  // Just inside the leg from the front of the calf, where the body has no muscle.
  await picks(0, 51, 165, 'inside the calf').toBe('calves');

  // The narrow hamstring beside the adductor, with a real tap.
  await tapShape(page, muscles, 'hamstrings-inner');
  await expect(readout).toHaveText('hamstrings · 0 sets · not yet');
});

test('the body map keeps its shades in another theme', async ({ page }) => {
  const muscles = await squatWeek(page);
  const bands = async () => (await figures(muscles).locator('[data-muscle]').evaluateAll((els) => els.map((e) => `${e.getAttribute('data-shape')} ${e.getAttribute('data-band')}`))).join();
  const dark = await bands();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'midnight');
  await useTheme(page, 'midnight', 'light', 'paper');
  await expect(figures(muscles)).toHaveAttribute('aria-label', /^body map, this week: most sets glutes 3, then quads 3/);
  expect(await bands()).toBe(dark);
  await tapShape(page, muscles, 'quads-outer');
  await expect(muscles.locator('p[aria-live="polite"]')).toHaveText('quads · 3 sets · today · dumbbell back squat');
  await useTheme(page, 'paper', 'dark', 'midnight');
  expect(await bands()).toBe(dark);
});
