import type { Page } from '@playwright/test';
import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/*
 * Restoring a backup (docs/specs/phase-24-data-safety.md): merged record by record, last write
 * wins, with a confirm sheet first and undo after.
 */

const TEMPLATE = 'strength + cardio, 5 days';

/** Backs up through a stand-in share sheet and returns the file's text. */
async function backUpText(page: Page): Promise<string> {
  await page.evaluate(() => {
    const w = window as unknown as { __shared?: string };
    Object.defineProperty(navigator, 'canShare', { configurable: true, value: () => true });
    Object.defineProperty(navigator, 'share', { configurable: true, value: async (d: { files: File[] }) => void (w.__shared = await d.files[0]!.text()) });
  });
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'back up', exact: true }).click();
  await page.getByRole('dialog', { name: 'back up' }).getByRole('button', { name: 'save file' }).click();
  await expect(page.getByText('backup saved')).toBeVisible();
  return (await page.evaluate(() => (window as unknown as { __shared?: string }).__shared))!;
}

const pick = (page: Page, text: string, name = 'backup.json') => page.getByLabel('backup file').setInputFiles({ name, mimeType: 'application/json', buffer: Buffer.from(text) });

async function signInAgain(page: Page, email: string) {
  await page.goto('/');
  await page.getByLabel('email').fill(email);
  await page.getByRole('button', { name: 'email me a code' }).click();
  await page.getByLabel('code from the email').fill('123456');
  await page.getByRole('button', { name: 'sign in' }).click();
  await expect(page.getByRole('heading', { name: 'workout' })).toBeVisible();
}

test("a backup restores into a new account, and reaches the account's other phones", async ({ page, browser }) => {
  await signIn(page, uniqueEmail('restore-old'));
  await createFromTemplate(page);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByText('nothing waiting')).toBeVisible();
  const file = await backUpText(page);

  // A new account on another phone: nothing there yet.
  const email = uniqueEmail('restore-new');
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 } });
  await stubGoogle(ctx);
  const phone = await ctx.newPage();
  await signIn(phone, email);
  await expect(phone.getByText('no programs yet')).toBeVisible();
  await phone.getByRole('button', { name: 'account', exact: true }).click();
  await pick(phone, file);
  const sheet = phone.getByRole('dialog', { name: 'restore' });
  await expect(sheet.getByRole('list', { name: 'what it changes' })).toContainText(/my programs: adds \d+/);
  await sheet.getByRole('button', { name: 'restore', exact: true }).click();
  await expect(phone.getByText(/^restored \d+ records$/)).toBeVisible();
  await phone.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(phone.getByText(TEMPLATE).first()).toBeVisible();
  await phone.getByRole('button', { name: 'account', exact: true }).click();
  await expect(phone.getByText('nothing waiting')).toBeVisible();

  // The same account on a third phone gets it from the server.
  const third = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await signInAgain(third, email);
  await expect(third.getByText(TEMPLATE).first()).toBeVisible();
  await ctx.close();
});

test('restoring keeps edits made after the backup; undo takes back what it added', async ({ page }) => {
  await signIn(page, uniqueEmail('restore-merge'));
  await createFromTemplate(page);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByText('nothing waiting')).toBeVisible();
  const file = await backUpText(page);

  // Renamed after the backup: newer here, so the restore keeps it.
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'edit program' }).click();
  const name = page.getByLabel('name');
  await name.fill('renamed after');
  await name.blur();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await pick(page, file);
  const sheet = page.getByRole('dialog', { name: 'restore' });
  await expect(sheet.getByRole('list', { name: 'what it changes' })).toContainText(/1 already newer here/);

  // A weigh-in only in the file: add one to it by hand, as an older backup might have.
  await page.keyboard.press('Escape');
  const withWeighIn = JSON.parse(file) as { account: { bodyEntries: object[] } };
  withWeighIn.account.bodyEntries.push({ id: 'w-2026-11-02', date: '2026-11-02', weight: 180, unit: 'lb', createdAt: 1, updatedAt: 1 });
  await pick(page, JSON.stringify(withWeighIn));
  await expect(sheet.getByRole('list', { name: 'what it changes' })).toContainText('your account: adds 1');
  await sheet.getByRole('button', { name: 'restore', exact: true }).click();
  await expect(page.getByText('restored 1 record')).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(page.getByText('renamed after').first()).toBeVisible();
  await page.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(page.getByRole('region', { name: 'body weight' })).toContainText('180 lb');
  await page.getByRole('button', { name: 'undo' }).click();
  await expect(page.getByRole('region', { name: 'body weight' })).not.toContainText('180 lb');
});

test('files that are not backups are refused in plain words; a backup picked in programs points to account', async ({ page }) => {
  await signIn(page, uniqueEmail('restore-bad'));
  await page.getByRole('button', { name: 'account', exact: true }).click();
  const sheet = page.getByRole('dialog', { name: 'restore' });
  await pick(page, '{"hello":"world"}');
  await expect(sheet.getByRole('alert')).toHaveText("this isn't a workout guy backup");
  await page.keyboard.press('Escape');
  await pick(page, JSON.stringify({ format: 'liftlog-backup', version: 2, spaces: [], account: {} }));
  await expect(sheet.getByRole('alert')).toHaveText('this file is from a newer version of the app: reopen it to update, then try again');
  await page.keyboard.press('Escape');

  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByLabel('import file').setInputFiles({ name: 'backup.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify({ format: 'liftlog-backup', version: 1, spaces: [], account: {} })) });
  await expect(page.getByText("that's a full backup: restore it from account → restore")).toBeVisible();
});

test("a restore isn't stuck behind another tab whose sync the server never answers, and what that tab sent arrives once", async ({ page, context }) => {
  const email = uniqueEmail('restore-stuck');
  await signIn(page, email);
  await createFromTemplate(page);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByText('nothing waiting')).toBeVisible();
  // One more program for the restore to bring: the file's, under another id.
  const file = (await backUpText(page)).replaceAll(/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/g, (id) => (id.startsWith('0') ? '1' : '0') + id.slice(1)).replaceAll(TEMPLATE, 'from the backup');

  // The other tab's push reaches the server, but its answer doesn't come back until much later.
  const stuck = await context.newPage();
  await stubGoogle(stuck);
  await stuck.clock.install();
  await stuck.goto('/');
  await expect(stuck.getByText('on week 1 of 6')).toBeVisible();
  let late: (() => Promise<void>) | undefined;
  await stuck.route('**/rest/v1/rpc/push_records', async (route) => {
    if (late || route.request().method() !== 'POST') return route.continue();
    late = async () => {};
    const response = await route.fetch();
    late = () => route.fulfill({ response }).catch(() => undefined);
  });
  // This tab's pushes fail until that one is on its way, so only the other tab can send the edit
  // below. Opening a tab starts a sync in both, and on a slow machine this one's was still running
  // after the edit, and sent it.
  await page.route('**/rest/v1/rpc/push_records', (route) => (late ? route.continue() : route.abort()));
  await stuck.getByRole('button', { name: 'program options' }).click();
  await stuck.getByRole('button', { name: 'edit program' }).click();
  await stuck.getByLabel('name').fill('renamed there');
  await stuck.getByLabel('name').blur();
  // At once, not 2 s after the edit. Not with "sync now": if a sync is under way already and sends
  // it, the button is disabled until that one gives up.
  await stuck.goto('/#/sync');
  await stuck.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
  await expect.poll(() => late !== undefined).toBe(true);

  await pick(page, file);
  const sheet = page.getByRole('dialog', { name: 'restore' });
  await sheet.getByRole('button', { name: 'restore', exact: true }).click();
  await page.waitForTimeout(500);
  await expect(sheet).toBeVisible();
  await stuck.clock.runFor(31_000);
  await expect(page.getByText(/^restored \d+ records$/)).toBeVisible();
  await expect(sheet).toHaveCount(0);

  // The answer comes after all, and the tab syncs again.
  await late!();
  await stuck.getByRole('button', { name: 'sync now' }).click();
  await expect(stuck.getByText('nothing waiting')).toBeVisible();

  // Another phone gets both programs, once each.
  const third = await (await context.browser()!.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await signInAgain(third, email);
  await expect(third.getByText('renamed there')).toHaveCount(1);
  await expect(third.getByText('from the backup')).toHaveCount(1);
});
