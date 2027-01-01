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
  // The field changes together with the line. When it followed a moment later, a weight typed just
  // then was added to the old one: 140 and 45 became 14045.
  const line140 = page.getByRole('button', { name: /^plates: bar \+ 45 · 2\.5 \/ side/ });
  await weight.evaluate((field: HTMLInputElement) => {
    const plates = document.querySelector('[aria-label^="plates:"]')!;
    new MutationObserver(() => { field.dataset.withLine ??= field.value; }).observe(plates, { attributes: true, childList: true, characterData: true, subtree: true });
  });
  await page.getByRole('button', { name: 'increase weight' }).click();
  await expect(line140).toBeVisible();
  await expect(weight).toHaveAttribute('data-with-line', '140');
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

test('a quick swap for today: one tap from a suggestion, undone, then done and logged in the planned slot', async ({ page }) => {
  await signIn(page, uniqueEmail('swap'));
  await createFromTemplate(page);
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /overhead press/ }).click();

  // Two taps: swap, then a suggestion.
  await page.getByRole('button', { name: '↔ swap' }).click();
  const sheet = page.getByRole('dialog', { name: 'swap for today' });
  await expect(sheet).toContainText('overhead press stays in the program');
  const first = sheet.getByRole('group', { name: 'similar exercises' }).getByRole('button').first();
  const picked = (await first.locator('span.truncate').textContent())!.trim();
  await first.click();
  await expect(page.getByRole('heading', { name: picked, level: 1 })).toBeVisible();
  await expect(page.getByText('↔ instead of overhead press')).toBeVisible();
  await expect(page.getByRole('region', { name: 'set 1 logger' })).toBeVisible();

  // The toast's undo puts it back.
  await expect(page.getByText(`swapped to ${picked} for today`)).toBeVisible();
  await page.getByRole('button', { name: 'undo', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'overhead press', level: 1 })).toBeVisible();
  await expect(page.getByRole('region', { name: 'set 1 logger' })).toBeVisible();

  // Any name will do; "undo swap" until something's logged on it.
  await page.getByRole('button', { name: '↔ swap' }).click();
  await page.getByRole('dialog', { name: 'swap for today' }).getByLabel('swap to').fill('landmine press');
  await page.getByRole('dialog', { name: 'swap for today' }).getByRole('button', { name: 'swap', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'landmine press', level: 1 })).toBeVisible();
  await expect(page.getByRole('button', { name: 'undo swap' })).toBeVisible();
  await page.getByLabel('weight', { exact: true }).fill('60');
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('button', { name: 'undo swap' })).toHaveCount(0);

  // In the workout, it's where the press was.
  await page.getByRole('button', { name: 'back', exact: true }).click();
  const cards = page.getByRole('main').getByRole('button').filter({ hasText: /^\S/ });
  const names = page.locator('main ul li .text-xl.font-bold');
  for (const [i, name] of ['dumbbell back squat', 'landmine press', 'romanian deadlift'].entries()) await expect(names.nth(i)).toHaveText(name);
  await expect(cards.filter({ hasText: 'landmine press' })).toContainText('↔ instead of overhead press');
  await page.getByRole('button', { name: 'end workout' }).click();

  // The program is as written; the day editor says what stood in for the press.
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'edit program' }).click();
  await page.getByRole('button', { name: /^strength a/ }).click();
  await expect(page.getByRole('button', { name: /^overhead press/ })).toContainText('swapped for landmine press');
  await expect(page.getByRole('button', { name: /^landmine press/ })).toHaveCount(0);
});

test("a client's quick swap reaches the trainer, linked to the exercise they planned", async ({ browser }) => {
  test.setTimeout(90_000);
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();
  await signIn(trainer, uniqueEmail('swaptrainer'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('sam');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();
  await trainer.goto('/#/sync');
  await expect(trainer.getByText('nothing waiting')).toBeVisible();

  await signIn(client, uniqueEmail('sam'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await startWorkout(client, 'strength a');
  await client.getByRole('button', { name: /overhead press/ }).click();
  await client.getByRole('button', { name: '↔ swap' }).click();
  await client.getByRole('dialog', { name: 'swap for today' }).getByLabel('swap to').fill('landmine press');
  await client.getByRole('dialog', { name: 'swap for today' }).getByRole('button', { name: 'swap', exact: true }).click();
  await expect(client.getByRole('heading', { name: 'landmine press', level: 1 })).toBeVisible();
  // The client made it in this workout: theirs to undo.
  await expect(client.getByRole('button', { name: 'undo swap' })).toBeVisible();
  await client.getByRole('button', { name: '✓ set complete' }).click();
  await client.goto('/#/sync');
  await expect(client.getByText('nothing waiting')).toBeVisible();
  await expect(client.getByText(/refused|couldn't/i)).toHaveCount(0);

  await trainer.getByRole('button', { name: 'sync now' }).click();
  await expect(trainer.getByText('up to date')).toBeVisible();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await trainer.getByRole('button', { name: 'program options' }).click();
  await trainer.getByRole('button', { name: 'edit program' }).click();
  await trainer.getByRole('button', { name: /^strength a/ }).click();
  await expect(trainer.getByRole('button', { name: /^overhead press/ })).toContainText('swapped for landmine press');
});
