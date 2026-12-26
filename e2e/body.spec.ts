import { expect, stubGoogle, test } from './fixtures';
import type { Page } from '@playwright/test';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

/** Signs an existing account in on another phone (no account type to pick this time). */
async function signInAgain(page: Page, email: string) {
  await page.goto('/');
  await page.getByLabel('email').fill(email);
  await page.getByRole('button', { name: 'email me a code' }).click();
  await page.getByLabel('code from the email').fill('123456');
  await page.getByRole('button', { name: 'sign in' }).click();
  await expect(page.getByRole('heading', { name: 'workout' })).toBeVisible();
}

test('settings and weigh-ins belong to the account and follow it to another phone', async ({ browser }) => {
  test.setTimeout(60_000);
  const email = uniqueEmail('weigher');
  const phone = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await signIn(phone, email);

  // Settings: kilograms, an emoji for workout days, the combined view.
  await phone.getByRole('button', { name: 'account', exact: true }).click();
  const settings = phone.getByRole('region', { name: 'settings' });
  await expect(settings).toContainText('saved to your account');
  await settings.getByRole('radiogroup', { name: 'units' }).getByRole('radio', { name: 'kg' }).click();
  await settings.getByRole('button', { name: '💪' }).click();
  await settings.getByRole('radio', { name: 'combined' }).click();
  await expect(settings.getByRole('button', { name: '💪' })).toHaveAttribute('aria-pressed', 'true');
  // Themes: a sheet, dark or light at a time; a pick applies at once and the sheet stays to try another.
  await settings.getByRole('button', { name: 'theme: midnight. change it' }).click();
  const themes = phone.getByRole('dialog', { name: 'theme' });
  await themes.getByRole('button', { name: 'plum theme' }).click();
  await expect(phone.locator('html')).toHaveAttribute('data-theme', 'plum');
  await expect(phone.locator('html')).toHaveAttribute('data-scheme', 'dark');
  await themes.getByRole('radio', { name: /^light/ }).click();
  await themes.getByRole('button', { name: 'sand theme' }).click();
  await expect(phone.locator('html')).toHaveAttribute('data-theme', 'sand');
  await expect(phone.locator('html')).toHaveAttribute('data-scheme', 'light');
  await expect(themes.getByRole('button', { name: 'sand theme' })).toHaveAttribute('aria-pressed', 'true');
  await themes.getByRole('button', { name: 'done' }).click();
  await expect(settings.getByRole('button', { name: 'theme: sand. change it' })).toBeVisible();

  // Your own theme: start from navy, make the accent unreadable (refused), then a readable one.
  await settings.getByRole('button', { name: 'make your own theme' }).click();
  const own = settings.getByRole('region', { name: 'your own theme' });
  await own.getByLabel('start from a theme').selectOption('navy');
  await own.getByLabel('accent').fill('#111b2e');
  await expect(own).toContainText("the accent doesn't stand out");
  await expect(own.getByRole('button', { name: 'use this theme' })).toBeDisabled();
  await own.getByLabel('accent').fill('#f472b6');
  await own.getByRole('button', { name: 'use this theme' }).click();
  await expect(phone.locator('html')).toHaveAttribute('data-theme', 'custom');
  expect(await phone.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--color-hit').trim())).toBe('#f472b6');
  // Back to sand. The sheet opens on the kind in use: custom (navy-based) is dark.
  await settings.getByRole('button', { name: 'theme: custom. change it' }).click();
  await expect(themes.getByRole('radio', { name: /^dark/ })).toHaveAttribute('aria-checked', 'true');
  await themes.getByRole('radio', { name: /^light/ }).click();
  await themes.getByRole('button', { name: 'sand theme' }).click();
  // The custom one stays there to pick again.
  await expect(themes.getByRole('button', { name: 'custom theme' })).toBeVisible();
  await themes.getByRole('button', { name: 'done' }).click();

  // A weigh-in from the workout tab, in kg.
  await phone.getByRole('button', { name: 'workout', exact: true }).click();
  await phone.getByRole('button', { name: '+ log weight' }).click();
  const sheet = phone.getByRole('dialog', { name: 'log weight' });
  await expect(sheet).toContainText('weight (kg)');
  await sheet.getByRole('textbox', { name: 'weight' }).fill('80.5');
  await sheet.getByRole('textbox', { name: 'body fat' }).fill('18');
  await sheet.getByRole('button', { name: 'save' }).click();
  await phone.getByRole('button', { name: 'progress', exact: true }).click();
  const body = phone.getByRole('region', { name: 'body weight' });
  await expect(body).toContainText('80.5 kg');
  await expect(body).toContainText('18%');
  await phone.getByRole('button', { name: 'account', exact: true }).click();
  await phone.getByRole('button', { name: 'sync now' }).click();
  await expect(phone.getByText(/last synced today .* · nothing waiting/)).toBeVisible();

  // Another phone, same account: the same settings and weigh-in.
  const tablet = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await signInAgain(tablet, email);
  await tablet.getByRole('button', { name: 'account', exact: true }).click();
  const theirs = tablet.getByRole('region', { name: 'settings' });
  await expect(theirs.getByRole('radiogroup', { name: 'units' }).getByRole('radio', { name: 'kg' })).toHaveAttribute('aria-checked', 'true');
  await expect(theirs.getByRole('button', { name: '💪' })).toHaveAttribute('aria-pressed', 'true');
  await expect(tablet.locator('html')).toHaveAttribute('data-theme', 'sand');
  await tablet.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(tablet.getByRole('region', { name: 'body weight' })).toContainText('80.5 kg');
});

test('a client shares body weight with their trainer only when they turn it on', async ({ browser }) => {
  test.setTimeout(60_000);
  const [tc, cc] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(tc);
  await stubGoogle(cc);
  const trainer = await tc.newPage();
  const client = await cc.newPage();

  await signIn(trainer, uniqueEmail('coach'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('dana');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();

  await signIn(client, uniqueEmail('dana'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  // Joined only once it says so: the space shows before its first sync is done.
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByRole('button', { name: /showing training with coach-/ })).toBeVisible();
  await client.getByRole('button', { name: '+ log weight' }).click();
  await client.getByRole('dialog', { name: 'log weight' }).getByRole('textbox', { name: 'weight' }).fill('150');
  await client.getByRole('dialog', { name: 'log weight' }).getByRole('button', { name: 'save' }).click();
  await client.getByRole('button', { name: 'account', exact: true }).click();
  const share = client.getByRole('checkbox', { name: /share my body weight with coach-/ });
  await expect(share).not.toBeChecked();
  await client.getByRole('button', { name: 'sync now' }).click();
  await expect(client.getByText('up to date')).toBeVisible();

  // Not shared: the trainer is told so.
  await trainer.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(trainer.getByRole('region', { name: 'body weight' })).toContainText("dana doesn't share their body weight with you");

  // Shared: the trainer sees it (read-only).
  await share.check();
  await expect(client.getByRole('status')).toContainText('sharing your body weight');
  await trainer.reload();
  const theirs = trainer.getByRole('region', { name: 'body weight' });
  await expect(theirs).toContainText('150 lb');
  await expect(theirs.getByRole('button', { name: '+ log' })).toHaveCount(0);

  // Turned off again: gone.
  await share.uncheck();
  await expect(client.getByRole('status')).toContainText('stopped sharing');
  await trainer.reload();
  await expect(trainer.getByRole('region', { name: 'body weight' })).toContainText("doesn't share");
});

test("a session that ends without a sign-out leaves nothing to the next account, and an unsent weigh-in waits for its own", async ({ page }) => {
  test.setTimeout(60_000);
  const first = uniqueEmail('first');
  await signIn(page, first);
  // A weigh-in that can't be sent, then the session goes, as when it's signed out on another device.
  await page.route('**/rest/v1/rpc/push_account_records', (route) => route.abort());
  await page.getByRole('button', { name: '+ log weight' }).click();
  const sheet = page.getByRole('dialog', { name: 'log weight' });
  await sheet.getByRole('textbox', { name: 'weight' }).fill('181.5');
  await sheet.getByRole('button', { name: 'save' }).click();
  await expect(sheet).toHaveCount(0);
  await page.evaluate(() => localStorage.removeItem(Object.keys(localStorage).find((k) => k.endsWith('-auth-token'))!));
  await page.unroute('**/rest/v1/rpc/push_account_records');

  // The next account picks its own type (signIn), and sees and sends nothing of the first's.
  const sent: string[] = [];
  page.on('request', (r) => void (r.url().endsWith('/push_account_records') && sent.push(r.postData() ?? '')));
  await signIn(page, uniqueEmail('second'), 'trainer');
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'progress' })).toBeVisible();
  await expect(page.getByText('181.5')).toHaveCount(0);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'sync now' }).click();
  await expect(page.getByText(/last synced today .* · nothing waiting/)).toBeVisible();
  expect(sent.join()).not.toContain('181.5');
  await page.getByRole('button', { name: 'sign out' }).click();
  await expect(page.getByRole('button', { name: 'email me a code' })).toBeVisible();

  await signInAgain(page, first);
  await expect.poll(() => sent.join()).toContain('181.5');
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(page.getByRole('region', { name: 'body weight' })).toContainText('181.5');
});

test("a workout that couldn't be sent before another account signed in here goes up when its own is back", async ({ page }) => {
  test.setTimeout(60_000);
  const first = uniqueEmail('first');
  await signIn(page, first);
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'sync now' }).click();
  await expect(page.getByText(/last synced today .* · nothing waiting/)).toBeVisible();
  await page.route('**/rest/v1/rpc/push_records', (route) => route.abort());
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await expect(page.getByRole('timer', { name: 'rest timer' })).toBeVisible();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: 'end workout' }).click();
  await expect(page.getByLabel('1 workout', { exact: true })).toBeVisible();
  await page.evaluate(() => localStorage.removeItem(Object.keys(localStorage).find((k) => k.endsWith('-auth-token'))!));
  await page.unroute('**/rest/v1/rpc/push_records');

  await signIn(page, uniqueEmail('second'));
  await expect(page.getByText('no programs yet')).toBeVisible();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'sign out' }).click();
  await expect(page.getByRole('button', { name: 'email me a code' })).toBeVisible();

  await signInAgain(page, first);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await expect(page.getByLabel('1 workout', { exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(page.getByRole('button', { name: /dumbbell back squat.*1 session/ })).toBeVisible();
});
