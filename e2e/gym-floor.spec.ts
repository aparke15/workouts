import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('the bar and plates are set once in the account settings, per unit', async ({ page }) => {
  await signIn(page, uniqueEmail('plates'));
  await page.getByRole('button', { name: 'account', exact: true }).click();
  const plates = page.getByRole('region', { name: 'plates' });
  await expect(plates.getByRole('radio', { name: 'lb' })).toHaveAttribute('aria-checked', 'true');
  await expect(plates.getByRole('button', { name: '45 lb bar' })).toHaveAttribute('aria-pressed', 'true');
  await plates.getByRole('button', { name: '35 lb bar' }).click();
  await expect(plates.getByLabel('barbell weight (lb)')).toHaveValue('35');
  await plates.getByRole('button', { name: '35 lb plates' }).click();
  await expect(plates.getByRole('button', { name: '35 lb plates' })).toHaveAttribute('aria-pressed', 'false');

  // Kilograms keep their own.
  await plates.getByRole('radio', { name: 'kg' }).click();
  await expect(plates.getByRole('button', { name: '20 kg bar' })).toHaveAttribute('aria-pressed', 'true');
  await expect(plates.getByRole('button', { name: '1.25 kg plates' })).toHaveAttribute('aria-pressed', 'true');

  await page.reload();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  const again = page.getByRole('region', { name: 'plates' });
  await expect(again.getByRole('button', { name: '35 lb bar' })).toHaveAttribute('aria-pressed', 'true');
  await expect(again.getByRole('button', { name: '35 lb plates' })).toHaveAttribute('aria-pressed', 'false');
  await expect(again.getByRole('button', { name: '45 lb plates' })).toHaveAttribute('aria-pressed', 'true');
});

test('the logger shows the plates to load under the weight, and the sheet offers the nearest loads', async ({ page }) => {
  await signIn(page, uniqueEmail('plateline'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /overhead press/ }).click();
  const weight = page.getByLabel('weight', { exact: true });

  // Zero taps: the line follows the weight.
  await weight.fill('135');
  await expect(page.getByRole('button', { name: /^plates: bar \+ 45 \/ side/ })).toBeVisible();
  await page.getByRole('button', { name: 'increase weight' }).click();
  await expect(page.getByRole('button', { name: /^plates: bar \+ 45 · 2\.5 \/ side/ })).toBeVisible();
  await weight.fill('45');
  await expect(page.getByRole('button', { name: /^plates: just the bar/ })).toBeVisible();
  await weight.fill('40');
  await expect(page.getByText('less than the bar (45)')).toBeVisible();

  // Can't be loaded: the nearest, and picking one sets the weight.
  await weight.fill('137.5');
  const line = page.getByRole('button', { name: /^plates: can't load 137\.5 · nearest 135 or 140/ });
  await expect(line).toBeVisible();
  await line.click();
  const sheet = page.getByRole('dialog', { name: '137.5 lb' });
  await sheet.getByRole('button', { name: /^140 lb · bar \+ 45 · 2\.5 \/ side/ }).click();
  await expect(sheet).toHaveCount(0);
  await expect(weight).toHaveValue('140');

  // The sheet: plates per side, and another bar for a look.
  await page.getByRole('button', { name: /^plates: bar \+ 45 · 2\.5/ }).click();
  const detail = page.getByRole('dialog', { name: '140 lb' });
  await expect(detail.getByRole('region', { name: 'plates per side' })).toContainText('45 · 2.5');
  await detail.getByRole('button', { name: '35 lb bar' }).click();
  await expect(detail.getByRole('region', { name: 'plates per side' })).toContainText('45 · 5');
  await detail.getByRole('button', { name: 'change plates in settings' }).click();

  // A 35 lb bar in the settings: the line follows.
  await page.getByRole('region', { name: 'plates' }).getByRole('button', { name: '35 lb bar' }).click();
  await page.goBack();
  await weight.fill('135');
  await expect(page.getByRole('button', { name: /^plates: bar \+ 45 · 5 \/ side/ })).toBeVisible();

  // Dumbbells: no plates.
  await page.getByRole('button', { name: 'back' }).click();
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('50');
  await expect(page.getByRole('button', { name: /^plates:/ })).toHaveCount(0);
});

test("an exercise's bar and unit pick the plates", async ({ page }) => {
  await signIn(page, uniqueEmail('kgbar'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /overhead press/ }).click();
  await page.getByRole('button', { name: 'edit exercise / goals' }).click();
  await page.getByRole('button', { name: 'edit', exact: true }).click();
  const form = page.getByRole('dialog', { name: 'edit overhead press' });
  await expect(form.getByRole('radiogroup', { name: 'bar' }).getByRole('radio', { name: 'barbell' })).toHaveAttribute('aria-checked', 'true');
  await expect(form).toContainText('guessed from the name');
  await form.getByRole('radiogroup', { name: 'unit' }).getByRole('radio', { name: 'kg' }).click();
  await form.getByRole('radiogroup', { name: 'bar' }).getByRole('radio', { name: 'EZ' }).click();
  await form.getByRole('button', { name: 'save' }).click();
  await page.goBack();

  // A 10 kg EZ bar with kilogram plates.
  await page.getByLabel('weight', { exact: true }).fill('60');
  await expect(page.getByRole('button', { name: /^plates: bar \+ 25 \/ side/ })).toBeVisible();
  await page.getByLabel('weight', { exact: true }).fill('62.5');
  await expect(page.getByRole('button', { name: /^plates: bar \+ 25 · 1\.25 \/ side/ })).toBeVisible();
});

test('a warm-up ramp above set 1: ticked off, kept while moving around, never logged', async ({ page }) => {
  await signIn(page, uniqueEmail('warmup'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /overhead press/ }).click();
  // No goal weight yet: nothing to warm up to.
  await expect(page.getByRole('region', { name: 'warm-up' })).toHaveCount(0);

  await page.getByRole('button', { name: 'edit exercise / goals' }).click();
  await page.getByRole('button', { name: 'edit', exact: true }).click();
  const form = page.getByRole('dialog', { name: 'edit overhead press' });
  await form.getByLabel('start weight', { exact: true }).fill('225');
  await form.getByRole('button', { name: 'save' }).click();
  await page.goBack();

  // Collapsed until opened.
  const warmup = page.getByRole('region', { name: 'warm-up' });
  await expect(warmup.getByRole('button', { name: /warm-up · 4 sets/ })).toHaveAttribute('aria-expanded', 'false');
  await expect(warmup.locator('button[aria-pressed]')).toHaveCount(0);
  await warmup.getByRole('button', { name: /warm-up · 4 sets/ }).click();
  const steps = warmup.locator('button[aria-pressed]');
  await expect(steps).toHaveCount(4);
  await expect(steps.nth(0)).toContainText('bar × 10');
  await expect(steps.nth(1)).toContainText('110 × 5');
  await expect(steps.nth(1)).toContainText('25 · 5 · 2.5 / side');
  await expect(steps.nth(2)).toContainText('155 × 3');
  await expect(steps.nth(3)).toContainText('190 × 1');
  await steps.nth(0).click();
  await steps.nth(1).click();
  await expect(steps.nth(1)).toHaveAttribute('aria-pressed', 'true');

  // Off to another exercise and back: the ticks stay.
  await page.getByRole('button', { name: 'back' }).click();
  await page.getByRole('button', { name: /overhead press/ }).click();
  await expect(warmup.getByRole('button', { name: /warm-up · 4 sets · 2 done/ })).toBeVisible();

  // Log set 1: the warm-up is gone, and only the work set was logged.
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(warmup).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'set 1' })).toContainText('225 lb × 12');
  await expect(page.getByText('new PR')).toHaveCount(0);
});
