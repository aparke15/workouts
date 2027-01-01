import { readFile } from 'node:fs/promises';
import type { Page } from '@playwright/test';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/*
 * Backups (docs/specs/phase-24-data-safety.md): one file with every space the account trains
 * and its own records, handed to the share sheet (stubbed here to catch the file) or downloaded.
 */

/** Stands in for iOS's share sheet: it takes files, and keeps the last one's text on window.__shared. */
const stubShare = (page: Page) =>
  page.addInitScript(() => {
    const w = window as unknown as { __shared?: string };
    Object.defineProperty(navigator, 'canShare', { configurable: true, value: (d?: { files?: File[] }) => !!d?.files?.length });
    Object.defineProperty(navigator, 'share', {
      configurable: true,
      value: async (d: { files: File[] }) => {
        w.__shared = await d.files[0]!.text();
      },
    });
  });

type BackupFile = { format: string; version: number; source: string; spaces: { name: string; role: string; personal: boolean; records: Record<string, { name?: string }[]> }[]; account: Record<string, unknown[]> };

async function backUp(page: Page) {
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'back up', exact: true }).click();
  const sheet = page.getByRole('dialog', { name: 'back up' });
  await expect(sheet.getByRole('button', { name: 'save file' })).toBeVisible();
  return sheet;
}

test("a trainer's backup holds their programs and every client space, and no emails", async ({ page }) => {
  await stubShare(page);
  const email = uniqueEmail('backup-trainer');
  await signIn(page, email, 'trainer');
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'switch' }).click();
  await page.getByRole('button', { name: '+ add a client' }).click();
  await page.getByLabel("client's name").fill('sam');
  await page.getByRole('button', { name: 'add client' }).click();
  await expect(page.getByRole('button', { name: /showing sam \(client\)/ })).toBeVisible();

  const sheet = await backUp(page);
  await expect(sheet.getByRole('list', { name: "what's in it" })).toContainText('my programs: 1 program, 0 sets');
  await expect(sheet.getByRole('list', { name: "what's in it" })).toContainText('sam (client): 0 programs, 0 sets');
  await sheet.getByRole('button', { name: 'save file' }).click();
  await expect(page.getByText('backup saved')).toBeVisible();
  await expect(page.getByLabel('storage')).toContainText('backed up today');

  const text = await page.evaluate(() => (window as unknown as { __shared?: string }).__shared);
  expect(text).toBeTruthy();
  expect(text).not.toContain(email);
  expect(text).not.toContain('@example.test');
  const file = JSON.parse(text!) as BackupFile;
  expect(file).toMatchObject({ format: 'liftlog-backup', version: 1, source: 'server' });
  expect(file.spaces.map((s) => [s.name, s.role, s.personal])).toEqual([
    ['my programs', 'trainer', true],
    ['sam', 'trainer', false],
  ]);
  expect(file.spaces[0]!.records['programs']!.map((p) => p.name)).toEqual(['strength + cardio, 5 days']);
  expect(Object.keys(file.account)).toEqual(['bodyEntries', 'accountSettings', 'timers', 'checkIns']);
});

test('without a share sheet, the backup downloads', async ({ page }) => {
  await page.addInitScript(() => Object.defineProperty(navigator, 'canShare', { configurable: true, value: undefined }));
  await signIn(page, uniqueEmail('backup-download'));
  await createFromTemplate(page);
  const sheet = await backUp(page);
  const [download] = await Promise.all([page.waitForEvent('download'), sheet.getByRole('button', { name: 'save file' }).click()]);
  expect(download.suggestedFilename()).toMatch(/^workout-guy-backup-\d{4}-\d\d-\d\d\.json$/);
  const file = JSON.parse(await readFile((await download.path())!, 'utf8')) as BackupFile;
  expect(file.spaces).toHaveLength(1);
  expect(file.spaces[0]!.records['programs']).toHaveLength(1);
  await expect(page.getByLabel('storage')).toContainText('backed up today');
});

test("offline, the backup says it holds only this phone; closing the share sheet doesn't count as backed up", async ({ page, context }) => {
  await stubShare(page);
  await page.addInitScript(() => {
    // The person closes the share sheet without saving.
    Object.defineProperty(navigator, 'share', { configurable: true, value: async () => Promise.reject(new DOMException('closed', 'AbortError')) });
  });
  await signIn(page, uniqueEmail('backup-offline'));
  await createFromTemplate(page);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await context.setOffline(true);
  const sheet = await backUp(page);
  await expect(sheet.getByRole('alert')).toHaveText("offline: this backup has only my programs and what's on this phone.");
  await sheet.getByRole('button', { name: 'save file' }).click();
  // Still open, and not counted as a backup.
  await expect(sheet.getByRole('button', { name: 'save file' })).toBeEnabled();
  await page.keyboard.press('Escape');
  await expect(page.getByLabel('storage')).toContainText('backed up never');
});

test('signed in, the backup nudge shows only when the last sync is over 30 days old', async ({ page, context }) => {
  await signIn(page, uniqueEmail('backup-nudge'));
  await createFromTemplate(page);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  const nudge = page.getByRole('region', { name: 'back up' });
  await expect(nudge).toHaveCount(0);
  // Offline, as if the last sync and the program were over a month old. (Moving the clock
  // instead would also expire the sign-in.)
  await context.setOffline(true);
  // "nothing waiting" can show before a sync is over, and its end writes the time of the last sync.
  // Once the app says it's offline, that sync is over, and later ones stop before they write it.
  await expect(page.getByRole('button', { name: 'sync: offline' })).toBeVisible();
  await page.evaluate(
    () =>
      new Promise<void>((resolve, reject) => {
        const open = indexedDB.open('liftlog');
        open.onerror = () => reject(open.error);
        open.onsuccess = () => {
          const tx = open.result.transaction(['settings', 'programs'], 'readwrite');
          const month = Date.now() - 31 * 86400_000;
          tx.objectStore('settings').put({ key: 'sync.lastSyncedAt', value: String(month) });
          const programs = tx.objectStore('programs');
          programs.getAll().onsuccess = (e) => {
            for (const p of (e.target as IDBRequest<{ createdAt: number }[]>).result) programs.put({ ...p, createdAt: month });
          };
          tx.oncomplete = () => resolve();
          tx.onerror = () => reject(tx.error);
        };
      }),
  );
  await page.reload();
  await expect(nudge).toBeVisible();
  // Back online, a sync counts as leaving the phone.
  await context.setOffline(false);
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'sync now' }).click();
  await expect(page.getByLabel('storage')).toContainText('last synced today');
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await expect(nudge).toHaveCount(0);
});
