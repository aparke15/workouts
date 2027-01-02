import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';
import type { Page } from '@playwright/test';

/** Makes the library due for a refresh and syncs, as an hour later. */
async function refreshLibrary(page: Page) {
  await page.evaluate(
    () =>
      new Promise<void>((ok, fail) => {
        const open = indexedDB.open('liftlog');
        open.onerror = () => fail(open.error);
        open.onsuccess = () => {
          const tx = open.result.transaction('settings', 'readwrite');
          tx.objectStore('settings').put({ key: 'library.fetchedAt', value: '0' });
          tx.oncomplete = () => (open.result.close(), ok());
          tx.onerror = () => fail(tx.error);
        };
      }),
  );
  const answer = page.waitForResponse('**/rest/v1/rpc/library_list');
  await page.evaluate(() => window.dispatchEvent(new Event('online')));
  await answer;
}

test('a shared exercise can be reported, and an admin withdraws it without touching programs that use it', async ({ browser }) => {
  test.setTimeout(90_000); // three accounts
  const n = Math.floor(Math.random() * 1e6);
  const written = `synthetic loop ${n}`;
  const plain = `synthetic haul ${n}`;
  const phone = async () => (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();

  // Someone suggests two exercises, one with a how-to.
  const author = await phone();
  await signIn(author, uniqueEmail('author'));
  await createFromTemplate(author);
  await startWorkout(author, 'strength a');
  const sheet = author.getByRole('dialog', { name: 'add exercise' });
  for (const name of [written, plain]) {
    await author.getByRole('button', { name: '+ add exercise' }).click();
    await sheet.getByLabel('name').fill(name);
    const share = sheet.getByRole('region', { name: 'shared exercise library' });
    await share.getByRole('button', { name: 'lats' }).click();
    if (name === written) {
      await share.getByRole('button', { name: 'add a how-to (optional)' }).click();
      await share.getByLabel('how-to do it').fill('draw a slow loop');
    }
    await sheet.getByRole('button', { name: 'add to workout' }).click();
    await expect(author.getByRole('heading', { name })).toBeVisible();
    // Their own words: nothing to report.
    await expect(author.getByRole('link', { name: 'report a problem' })).toHaveCount(0);
    await author.getByRole('button', { name: 'back', exact: true }).click();
  }

  const admin = await phone();
  await signIn(admin, uniqueEmail('library-admin'));
  await admin.getByRole('button', { name: 'account', exact: true }).click();
  await expect(async () => {
    await admin.reload();
    await admin.getByRole('button', { name: /review suggestions \(\d+ waiting\)/ }).click();
    await expect(admin.getByRole('article', { name: `suggestion ${plain}` })).toBeVisible({ timeout: 2_000 });
  }).toPass();
  for (const name of [written, plain]) {
    const item = admin.getByRole('article', { name: `suggestion ${name}` });
    await item.getByRole('button', { name: 'approve' }).click();
    await expect(item).toHaveCount(0);
  }

  // Someone else reads them. A built-in exercise has no report link; these do.
  const reader = await phone();
  await signIn(reader, uniqueEmail('reader'));
  await createFromTemplate(reader);
  await startWorkout(reader, 'strength a');
  await refreshLibrary(reader);
  await reader.getByRole('button', { name: '+ add exercise' }).click();
  const add = reader.getByRole('dialog', { name: 'add exercise' });
  const guide = reader.getByRole('dialog', { name: /how to ·/ });
  const report = 'report a problem';
  await add.getByLabel('name').fill('romanian deadlift');
  await add.getByRole('button', { name: 'how to ›' }).click();
  await expect(guide).toContainText('general guidance');
  await expect(reader.getByRole('link', { name: report })).toHaveCount(0);
  await reader.keyboard.press('Escape');

  await add.getByLabel('name').fill(plain);
  const mail = async (href: string | null) => decodeURIComponent(href!.split('&body=')[1]!);
  const plainLink = add.getByRole('link', { name: report });
  expect(await mail(await plainLink.getAttribute('href'))).toMatch(new RegExp(`^exercise: ${plain}\nlibrary id: [0-9a-f-]{36}\n\nwhat happened:\n\n$`));
  await add.getByLabel('name').fill(written);
  await expect(plainLink).toHaveCount(0); // it is under the how-to instead
  await add.getByRole('button', { name: 'how to ›' }).click();
  await expect(guide).toContainText('draw a slow loop');
  const body = await mail(await guide.getByRole('link', { name: report }).getAttribute('href'));
  const id = /^library id: ([0-9a-f-]{36})$/m.exec(body)![1]!;
  expect(body).toContain(`exercise: ${written}\n`);
  await reader.keyboard.press('Escape');
  await add.getByRole('button', { name: 'add to workout' }).click();
  await expect(reader.getByRole('heading', { name: written })).toBeVisible();
  await expect(reader.getByRole('region', { name: 'how to' })).toBeVisible();

  // The admin finds it by the id in the report. Saying no to the question changes nothing.
  await admin.reload();
  await admin.getByRole('button', { name: 'withdraw an exercise' }).click();
  const withdraw = admin.getByRole('dialog', { name: 'withdraw an exercise' });
  const find = withdraw.getByLabel('find an approved exercise');
  const button = withdraw.getByRole('button', { name: `withdraw ${written}` });
  await find.fill(id);
  let asked = '';
  admin.once('dialog', (d) => ((asked = d.message()), void d.dismiss()));
  await button.click();
  expect(asked).toContain('exercises already in programs, and every logged set, stay');
  await expect(button).toBeVisible();
  await find.fill(`LOOP ${n}`);
  admin.once('dialog', (d) => void d.accept());
  await button.click();
  await expect(admin.getByRole('status')).toContainText('withdrawn');
  await expect(withdraw).toContainText('no approved exercise matches');
  await find.fill(plain);
  await expect(withdraw.getByRole('button', { name: `withdraw ${plain}` })).toBeVisible();

  // The reader's exercise stays in their workout. Its how-to goes, and search no longer finds it.
  await refreshLibrary(reader);
  await expect(reader.getByRole('region', { name: 'how to' })).toHaveCount(0);
  await expect(reader.getByRole('heading', { name: written })).toBeVisible();
  await reader.getByRole('button', { name: 'back', exact: true }).click();
  await reader.getByRole('button', { name: '+ add exercise' }).click();
  await add.getByLabel('name').fill(String(n));
  await expect(add.getByRole('list', { name: 'suggestions' }).getByRole('button', { name: new RegExp(plain) })).toBeVisible();
  await expect(add.getByRole('list', { name: 'suggestions' }).getByRole('button', { name: new RegExp(written) })).toHaveCount(0);
});
