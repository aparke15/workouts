import { expect, test } from './fixtures';
import { signIn, uniqueEmail } from './helpers';

test("a record the server refuses is named on the account screen, and the rest still syncs", async ({ page }) => {
  await signIn(page, uniqueEmail('refused'));
  // A weigh-in too large for the server (10 KB), waiting to sync: the app can't make one itself,
  // so it goes straight into this phone's database, marked as changed here.
  await page.evaluate(
    () =>
      new Promise<void>((resolve, reject) => {
        const open = indexedDB.open('liftlog');
        open.onerror = () => reject(open.error);
        open.onsuccess = () => {
          const tx = open.result.transaction('bodyEntries', 'readwrite');
          tx.objectStore('bodyEntries').put({ id: 'w-2026-12-03', date: '2026-12-03', weight: 180, unit: 'lb', note: 'x'.repeat(10_001), createdAt: 1, updatedAt: Date.now(), dirty: 1 });
          tx.oncomplete = () => resolve();
          tx.onerror = () => reject(tx.error);
        };
      }),
  );

  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'sync now' }).click();
  await expect(page.getByText("1 change couldn't sync")).toBeVisible();
  await expect(page.getByText('the weigh-in on 2026-12-03: too large to save to the server')).toBeVisible();
  // It's set aside, not stuck: nothing waits to sync, and the next sync goes through.
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await page.getByRole('button', { name: 'sync now' }).click();
  const storage = page.getByLabel('storage');
  await expect(storage).toContainText(/last synced today \d+:\d\d [ap]m · nothing waiting · 1 couldn't sync · backed up never/);
  await expect(page.getByText("1 change couldn't sync")).toBeVisible();
  // The storage line's count leads to the list.
  await storage.getByRole('link', { name: "1 couldn't sync" }).click();
  await expect(page.locator('#refused')).toBeInViewport();
  // The header says so too.
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(page.getByRole('button', { name: 'sync: not all synced' })).toBeVisible();
});

test('the last sync still shows after a relaunch offline', async ({ page, context }) => {
  await signIn(page, uniqueEmail('offline'));
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'sync now' }).click();
  const storage = page.getByLabel('storage');
  await expect(storage).toContainText(/last synced today/);
  await context.setOffline(true);
  await page.reload();
  await expect(page.getByText(/^offline\. /)).toBeVisible();
  await expect(storage).toContainText(/last synced today \d+:\d\d [ap]m · nothing waiting · backed up never/);
});
