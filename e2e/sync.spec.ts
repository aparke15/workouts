import { expect, test, type Page } from '@playwright/test';

/** Signs in on the sync screen with the stand-in server's fixed code. */
async function signIn(page: Page, email: string) {
  await page.goto('/#/sync');
  await page.getByLabel('email').fill(email);
  await page.getByRole('button', { name: 'email me a code' }).click();
  await page.getByLabel('code from the email').fill('123456');
  await page.getByRole('button', { name: 'sign in' }).click();
}

test('two phones share a program: one logs a set, the other sees it', async ({ browser }) => {
  const run = Date.now();
  const me = await (await browser.newContext()).newPage();
  const her = await (await browser.newContext()).newPage();

  // I sign in and create the space; my programs go up.
  await signIn(me, `me-${run}@example.test`);
  await me.getByRole('button', { name: 'create space' }).click();
  await expect(me.getByText('up to date')).toBeVisible();
  await expect(me.getByText('nothing waiting')).toBeVisible();
  const code = (await me.getByRole('button', { name: /^[0-9a-f]{8}$/ }).textContent())!.trim();

  // A rename on my phone, so we can tell her copy is the shared one.
  await me.goto('/#/edit');
  const name = me.getByLabel('name');
  await name.fill('summer block');
  await name.blur();

  // She signs in on her phone, joins with the code and takes the shared programs.
  await signIn(her, `her-${run}@example.test`);
  await her.getByLabel('invite code').fill(code);
  await her.getByRole('radio', { name: 'replace with shared' }).click();
  await her.getByRole('button', { name: 'join' }).click();
  await expect(her.getByText('up to date')).toBeVisible();

  await her.getByRole('button', { name: 'today' }).click();
  await expect(her.getByText('summer block · week 1 of 6')).toBeVisible();

  // She logs the first squat set at goal.
  await her.getByRole('button', { name: /dumbbell back squat/ }).click();
  await her.getByRole('button', { name: '✓ same as goal' }).click();
  await expect(her.getByRole('timer', { name: 'rest timer' })).toBeVisible();
  // Auto-sync after the edit.
  await her.goto('/#/sync');
  await expect(her.getByText('nothing waiting')).toBeVisible();

  // My phone picks it up when it comes back to the app.
  await me.goto('/#/sync');
  await me.getByRole('button', { name: 'sync now' }).click();
  await expect(me.getByText('up to date')).toBeVisible();
  await me.getByRole('button', { name: 'today' }).click();
  const squat = me.getByRole('button', { name: /dumbbell back squat/ });
  await expect(squat.locator('span.bg-hit')).toHaveCount(1);
});
