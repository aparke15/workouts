import type { Page } from '@playwright/test';
import { expect, test } from '../fixtures';
import { createFromTemplate } from '../helpers';

/*
 * A build without sync (playwright.config.ts, project local-only): this phone holds the only
 * copy, so after 30 days with no backup the workout tab nudges one.
 */

const DAY = 86400_000;
const nudge = (page: Page) => page.getByRole('region', { name: 'back up' });

/** Reopens the app with the clock `days` ahead of when the test started. */
async function reopenAfter(page: Page, start: number, days: number) {
  await page.clock.setSystemTime(start + days * DAY);
  await page.reload();
  await expect(page.getByRole('heading', { name: 'workout' })).toBeVisible();
}

test('after 30 days without a backup the workout tab nudges one; later snoozes a week; backing up clears it', async ({ page }) => {
  const start = Date.now();
  await page.clock.install({ time: start });
  await page.goto('/');
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await expect(nudge(page)).toHaveCount(0);

  await reopenAfter(page, start, 29);
  await expect(nudge(page)).toHaveCount(0);
  await reopenAfter(page, start, 31);
  await expect(nudge(page)).toContainText("nothing has left this phone for 30 days, and Safari can clear a home-screen app's storage");

  await nudge(page).getByRole('button', { name: 'later' }).click();
  await expect(nudge(page)).toHaveCount(0);
  await reopenAfter(page, start, 37);
  await expect(nudge(page)).toHaveCount(0);
  await reopenAfter(page, start, 39);
  await expect(nudge(page)).toBeVisible();

  // Back up now: the account screen opens on the back-up sheet; the file downloads.
  await page.evaluate(() => Object.defineProperty(navigator, 'canShare', { configurable: true, value: undefined }));
  await nudge(page).getByRole('button', { name: 'back up now' }).click();
  const sheet = page.getByRole('dialog', { name: 'back up' });
  await expect(sheet.getByRole('list', { name: "what's in it" })).toContainText('this phone: 1 program, 0 sets');
  await Promise.all([page.waitForEvent('download'), sheet.getByRole('button', { name: 'save file' }).click()]);
  await expect(page.getByLabel('storage')).toContainText('kept on this phone only · backed up today');
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await expect(nudge(page)).toHaveCount(0);
});

test('without sync, a backup restores onto the phone', async ({ page }) => {
  await page.goto('/');
  await createFromTemplate(page);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.evaluate(() => Object.defineProperty(navigator, 'canShare', { configurable: true, value: undefined }));
  await page.getByRole('button', { name: 'back up', exact: true }).click();
  const [download] = await Promise.all([page.waitForEvent('download'), page.getByRole('dialog', { name: 'back up' }).getByRole('button', { name: 'save file' }).click()]);
  const file = (await download.path())!;
  // A wiped phone.
  await page.evaluate(() => new Promise((resolve) => (indexedDB.deleteDatabase('liftlog').onsuccess = resolve)));
  await page.goto('/#/account');
  await page.reload();
  await page.getByLabel('backup file').setInputFiles(file);
  const sheet = page.getByRole('dialog', { name: 'restore' });
  await expect(sheet.getByRole('list', { name: 'what it changes' })).toContainText(/this phone: adds \d+/);
  await sheet.getByRole('button', { name: 'restore', exact: true }).click();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
});
