import type { Browser, Page, Route } from '@playwright/test';
import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/*
 * Switching the shown space: what the phone has that isn't up yet goes up first, a sync already
 * running is waited out, and a space the account has lost is never stored.
 */

/** Holds the requests `route` catches until `release()`. */
function gate() {
  let open!: () => void;
  const opened = new Promise<void>((r) => (open = r));
  return {
    hold: async (route: Route) => {
      await opened;
      await route.continue();
    },
    release: () => open(),
  };
}

const program = (page: Page, name: string) => page.getByText(name, { exact: true });

async function renameProgram(page: Page, name: string) {
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'edit program' }).click();
  const field = page.getByLabel('name');
  await field.fill(name);
  await field.blur();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
}

/** Starts a sync, or queues one after the sync under way (as coming back online does). */
const syncSoon = (page: Page) => page.evaluate(() => window.dispatchEvent(new Event('online')));

/** Makes the library due for a refresh, so the next sync asks for it last of all. */
const libraryDue = (page: Page) =>
  page.evaluate(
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

/** Whether any record on the phone (the database in db/db.ts, any table but settings, staged rows too) mentions `text`. */
const onPhone = (page: Page, text: string) =>
  page.evaluate(
    (text) =>
      new Promise<boolean>((ok, fail) => {
        const open = indexedDB.open('liftlog');
        open.onerror = () => fail(open.error);
        open.onsuccess = () => {
          const stores = [...open.result.objectStoreNames].filter((n) => n !== 'settings');
          const tx = open.result.transaction(stores, 'readonly');
          let found = false;
          for (const n of stores) {
            const all = tx.objectStore(n).getAll();
            all.onsuccess = () => (found ||= JSON.stringify(all.result).includes(text));
          }
          tx.oncomplete = () => (open.result.close(), ok(found));
          tx.onerror = () => fail(tx.error);
        };
      }),
    text,
  );

const synced = (page: Page) => expect(page.getByRole('button', { name: 'sync: synced' })).toBeVisible();

/** Opens the switch sheet from the workout tab and taps `to`. */
async function switchTo(page: Page, to: string | RegExp) {
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: /^showing / }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: to }).click();
}

/** A trainer with a program of their own and a client, ann, with "ann block". Shows ann's space. */
async function trainerWithTwoSpaces(page: Page) {
  const email = uniqueEmail('coach');
  await signIn(page, email, 'trainer');
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await renameProgram(page, 'my block');
  await page.getByRole('button', { name: /^showing / }).click();
  await page.getByRole('button', { name: '+ add a client' }).click();
  await page.getByLabel("client's name").fill('ann');
  await page.getByRole('button', { name: 'add client' }).click();
  await expect(page.getByRole('button', { name: /showing ann \(client\)/ })).toBeVisible();
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await renameProgram(page, 'ann block');
  await synced(page);
  return email;
}

test.describe.configure({ timeout: 90_000 });

test('a change not yet synced goes up before the switch', async ({ page }) => {
  await trainerWithTwoSpaces(page);
  // Nothing reaches the server until the switch has been asked for.
  const pushes = gate();
  await page.route('**/rest/v1/rpc/push_records', pushes.hold);
  await renameProgram(page, 'ann edited');
  await switchTo(page, /^my programs/);
  pushes.release();
  await expect(page.getByRole('status')).toContainText('switched to my programs');
  await expect(program(page, 'my block')).toBeVisible();

  await switchTo(page, /^ann/);
  await expect(page.getByRole('status')).toContainText('switched to ann');
  await expect(program(page, 'ann edited')).toBeVisible();
});

test('a switch waits out a sync already running, and an edit made meanwhile goes up first', async ({ page }) => {
  await trainerWithTwoSpaces(page);
  // A sync is held at its very end (the library, made due), after it last checked that nothing
  // waits to go up: an edit made now doesn't ride along in another round of it.
  await libraryDue(page);
  const library = gate();
  await page.route('**/rest/v1/rpc/library_list', library.hold);
  const held = page.waitForRequest('**/rest/v1/rpc/library_list');
  await syncSoon(page);
  await held;

  await switchTo(page, /^my programs/);
  // While it waits, the sheet is closed and ann's program renamed. The sync is let go at once,
  // well before the edit's own sync (2 s on) would send it: only the switch can.
  await page.keyboard.press('Escape');
  await renameProgram(page, 'ann meanwhile');
  library.release();
  await expect(page.getByRole('status')).toContainText('switched to my programs');
  await expect(program(page, 'my block')).toBeVisible();
  await expect(program(page, 'ann meanwhile')).toHaveCount(0);

  await switchTo(page, /^ann/);
  await expect(page.getByRole('status')).toContainText('switched to ann');
  await expect(program(page, 'ann meanwhile')).toBeVisible();
  await expect(program(page, 'my block')).toHaveCount(0);
});

test("offline, the switch is refused: the space shown stays, since the other couldn't load", async ({ page, context }) => {
  await trainerWithTwoSpaces(page);
  await context.setOffline(true);
  await switchTo(page, /^my programs/);
  await expect(page.getByRole('status')).toContainText('you need to be online for that');
  await page.keyboard.press('Escape');
  await expect(page.getByRole('button', { name: /showing ann \(client\)/ })).toBeVisible();
  await expect(program(page, 'ann block')).toBeVisible();

  // Back online, it goes ahead.
  await context.setOffline(false);
  await switchTo(page, /^my programs/);
  await expect(page.getByRole('status')).toContainText('switched to my programs');
  await expect(program(page, 'my block')).toBeVisible();
});

/** A trainer with a client, who has joined and is shown the trainer's program, "ann block". */
async function trainerWithClient(browser: Browser, { locks = true } = {}): Promise<{ trainer: Page; client: Page }> {
  const [tc, cc] = [await browser.newContext(), await browser.newContext()];
  if (!locks) await cc.addInitScript(() => Object.defineProperty(navigator, 'locks', { value: undefined }));
  await stubGoogle(tc);
  await stubGoogle(cc);
  const trainer = await tc.newPage();
  const client = await cc.newPage();
  await signIn(trainer, uniqueEmail('coach'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('ann');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();
  await renameProgram(trainer, 'ann block');
  await synced(trainer);

  await signIn(client, uniqueEmail('ann'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(program(client, 'ann block')).toBeVisible();
  await synced(client);
  return { trainer, client };
}

test("a client's late page cannot follow a sign-out into the next account", async ({ browser }) => {
  // Without Web Locks the second tab can finish signing out while a records
  // request is still in flight. Hold the actual response, not the request.
  const { trainer, client } = await trainerWithClient(browser, { locks: false });
  const other = await client.context().newPage();
  await other.goto('/#/sync');
  await expect(other.getByRole('button', { name: 'sign out' })).toBeEnabled();
  await expect(other.getByText('nothing waiting')).toBeVisible();
  const marker = 'private program from the previous account';
  const sent = trainer.waitForResponse(r => r.url().endsWith('/rpc/push_records') && !!r.request().postData()?.includes(marker));
  await renameProgram(trainer, marker);
  await sent;
  await synced(trainer);

  let deliver: (() => Promise<void>) | undefined;
  await client.route('**/rest/v1/records?*', async route => {
    const response = await route.fetch();
    if (!deliver && (await response.text()).includes(marker)) {
      deliver = () => route.fulfill({ response });
    } else {
      await route.fulfill({ response });
    }
  });
  await syncSoon(client);
  await expect.poll(() => !!deliver).toBe(true);
  await other.getByRole('button', { name: 'sign out' }).click();
  await expect(other.getByRole('button', { name: 'email me a code' })).toBeVisible();
  expect(await onPhone(other, 'ann block')).toBe(false);
  expect(await onPhone(other, marker)).toBe(false);

  const received = client.waitForResponse(async r => r.url().includes('/rest/v1/records?') && (await r.text()).includes(marker));
  await deliver!();
  await received;
  await expect(client.getByRole('button', { name: 'email me a code' })).toBeVisible();
  expect(await onPhone(client, marker)).toBe(false);

  const pushes: string[] = [];
  client.context().on('request', request => {
    if (request.url().endsWith('/rpc/push_records')) pushes.push(request.postData() ?? '');
  });
  await signIn(other, uniqueEmail('next'));
  // A new individual account has no personal space until its first program.
  // Exercise an actual push so an empty request list cannot pass the check.
  await createFromTemplate(other);
  await expect(other.getByText('on week 1 of 6')).toBeVisible();
  await synced(other);
  expect(pushes.length).toBeGreaterThan(0);
  expect(await onPhone(other, marker)).toBe(false);
  expect(pushes.join('')).not.toContain(marker);
});

for (const locks of [true, false]) {
  test(`a client space deleted in another tab while this one loads it leaves nothing in the trainer's own (${locks ? 'queued' : 'without Web Locks'})`, async ({ browser }) => {
    const context = await browser.newContext();
    if (!locks) await context.addInitScript(() => Object.defineProperty(navigator, 'locks', { value: undefined }));
    await stubGoogle(context);
    const page = await context.newPage();
    const email = await trainerWithTwoSpaces(page);
    await switchTo(page, /^my programs/);
    await expect(program(page, 'my block')).toBeVisible();
    await synced(page);
    const other = await context.newPage();
    await other.goto('/#/sync');
    await expect(other.getByRole('button', { name: 'sign out' })).toBeEnabled();
    await expect(other.getByText('nothing waiting')).toBeVisible();

    // Ann's space loads here, its page held after the server has read it.
    let deliver: (() => Promise<void>) | undefined;
    await page.route('**/rest/v1/records?*', async (route) => {
      const response = await route.fetch();
      if (!deliver && (await response.text()).includes('ann block')) deliver = () => route.fulfill({ response });
      else await route.fulfill({ response });
    });
    await switchTo(page, /^ann/);
    await expect.poll(() => !!deliver).toBe(true);

    let deleted = false;
    await other.route('**/rest/v1/rpc/delete_space', (route) => ((deleted = true), route.continue()));
    other.once('dialog', (d) => void d.accept());
    await other.getByRole('button', { name: 'delete space' }).click();
    if (locks) {
      await expect.poll(() => other.evaluate(async () => (await navigator.locks.query()).pending?.some((l) => l.name === 'workout-guy:sync'))).toBe(true);
      expect(deleted).toBe(false);
      await deliver!();
    }
    await expect(other.getByRole('status')).toContainText("ann's space deleted");
    if (!locks) {
      const late = page.waitForResponse(async (r) => r.url().includes('/rest/v1/records?') && (await r.text()).includes('ann block'));
      await deliver!();
      await late;
    }
    // Both tabs go on with the trainer's own programs.
    for (const tab of [page, other]) {
      await tab.getByRole('button', { name: 'workout', exact: true }).click();
      await expect(program(tab, 'my block')).toBeVisible();
      await synced(tab);
    }
    expect(await onPhone(page, 'ann block')).toBe(false);

    // So does the server: a new phone gets everything it has.
    const phone = await (await browser.newContext()).newPage();
    await stubGoogle(phone);
    await phone.goto('/');
    await phone.getByLabel('email').fill(email);
    await phone.getByRole('button', { name: 'email me a code' }).click();
    await phone.getByLabel('code from the email').fill('123456');
    await phone.getByRole('button', { name: 'sign in' }).click();
    await expect(program(phone, 'my block')).toBeVisible();
    await synced(phone);
    expect(await onPhone(phone, 'ann block')).toBe(false);
  });
}

test("a space the account was removed from is never stored, though its first page was already on the way", async ({ browser }) => {
  const { trainer, client } = await trainerWithClient(browser);
  const up = trainer.waitForResponse((r) => r.url().includes('/rest/v1/rpc/push_records') && !!r.request().postData()?.includes('secret block'));
  await renameProgram(trainer, 'secret block');
  await up;
  await synced(trainer);

  // The client's next sync asks for the space's first page before the server has said whether
  // the client is still in it. Hold that answer, and remove the client meanwhile.
  const spaces = gate();
  await client.route('**/rest/v1/rpc/my_spaces', spaces.hold);
  const page = client.waitForResponse(async (r) => r.url().includes('/rest/v1/records?') && (await r.text()).includes('secret block'));
  await syncSoon(client);
  await page;
  // Nothing of it is stored while the server hasn't said, not even for a moment.
  for (let i = 0; i < 10; i++) {
    expect(await onPhone(client, 'secret block')).toBe(false);
    await client.waitForTimeout(100);
  }

  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  trainer.once('dialog', (d) => void d.accept());
  await trainer.getByRole('button', { name: 'remove client' }).click();
  await expect(trainer.getByText('ann removed')).toBeVisible();
  spaces.release();

  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(client.getByText('no programs yet')).toBeVisible();
  await expect(program(client, 'secret block')).toHaveCount(0);
  await expect(program(client, 'ann block')).toHaveCount(0);
});
