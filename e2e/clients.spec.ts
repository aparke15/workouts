import type { Page, Route } from '@playwright/test';
import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/*
 * How the clients overview loads: only the list of clients is asked for before their cards, a card
 * shows when it's in without moving one that can be tapped, and one that can't be read doesn't
 * hold back the rest. (What's on a card is in trainer.spec.ts.)
 */

// Requests that go through a service worker can't be held or failed by a route.
test.use({ serviceWorkers: 'block' });

/** Calls the server as `token` (or signed out), from outside the app. */
async function call<T>(page: Page, url: string, data: object, token?: string): Promise<T> {
  const r = await page.request.post(url, { data, headers: token ? { authorization: `Bearer ${token}` } : {} });
  expect(r.ok()).toBe(true);
  return (await r.json()) as T;
}

/** The signed-in account's token. */
const tokenOf = (page: Page) =>
  page.evaluate(() => {
    const key = Object.keys(localStorage).find((k) => k.endsWith('-auth-token'))!;
    return (JSON.parse(localStorage.getItem(key)!) as { access_token: string }).access_token;
  });

/** Has someone join the space with `code` as its client, on the server. */
async function join(page: Page, api: string, code: string) {
  const email = uniqueEmail('client');
  await call(page, `${api}/auth/v1/otp`, { email });
  const client = await call<{ access_token: string }>(page, `${api}/auth/v1/verify`, { email, token: '123456', type: 'email' });
  await call(page, `${api}/rest/v1/rpc/join_space`, { p_code: code }, client.access_token);
}

/** Adds a client on the phone, which then shows their space; gives the space as the server has it. */
async function addClientHere(page: Page, api: string, name: string): Promise<{ id: string; invite_code: string }> {
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'switch' }).click();
  await page.getByRole('button', { name: '+ add a client' }).click();
  await page.getByLabel("client's name").fill(name);
  await page.getByRole('button', { name: 'add client' }).click();
  await expect(page.getByRole('button', { name: new RegExp(`^showing ${name}`) })).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  const spaces = await call<{ id: string; name: string; invite_code: string }[]>(page, `${api}/rest/v1/rpc/my_spaces`, {}, await tokenOf(page));
  return spaces.find((s) => s.name === name)!;
}

/** Makes a client space on the server, unknown to the phone until it next asks; `joined`: with a client in it. */
async function addElsewhere(page: Page, api: string, name: string, { joined = false } = {}): Promise<string> {
  const token = await tokenOf(page);
  const [space] = await call<{ id: string; invite_code: string }[]>(page, `${api}/rest/v1/rpc/create_space`, { p_name: name }, token);
  if (joined) await join(page, api, space!.invite_code);
  return space!.id;
}

/** Follows the calls to the server: where it is, and `settled`, which waits until the syncs are over. */
function server(page: Page) {
  let api = '';
  let last = Date.now();
  page.on('request', (r) => {
    if (!r.url().includes('/rest/v1/')) return;
    api = new URL(r.url()).origin;
    last = Date.now();
  });
  return {
    async settled(): Promise<string> {
      // Over once the server hasn't been asked anything for a while.
      await expect.poll(() => (api ? Date.now() - last : 0), { intervals: [100] }).toBeGreaterThan(1500);
      return api;
    },
  };
}

/** A signed-in trainer, settled, with no clients; gives where its server is. */
async function trainer(page: Page): Promise<string> {
  const calls = server(page);
  await signIn(page, uniqueEmail('coach'), 'trainer');
  return calls.settled();
}

/** Every call to the server from now on, by path. */
function watch(page: Page, api: string): string[] {
  const asked: string[] = [];
  page.on('request', (r) => {
    const url = new URL(r.url());
    if (url.origin === api && r.method() !== 'OPTIONS') asked.push(url.pathname.replace('/rest/v1/', ''));
  });
  return asked;
}

/** Within the app, so nothing syncs on the way. */
const openClients = (page: Page) => page.evaluate(() => void (location.hash = '#/clients'));
const leave = (page: Page) => page.evaluate(() => void (location.hash = '#/'));

const cards = (page: Page) => page.getByRole('list', { name: 'clients' }).getByRole('button');
const recordsOf = (space: string) => (url: URL) => url.pathname === '/rest/v1/records' && url.searchParams.get('space_id') === `eq.${space}`;

test('a client added since the last sync is there, and only the list of clients is asked for first', async ({ page }) => {
  const api = await trainer(page);
  await addElsewhere(page, api, 'ann');
  const asked = watch(page, api);

  await openClients(page);
  await expect(page.getByRole('button', { name: /^ann: hasn't joined yet/ })).toBeVisible();
  // A sync would have read the account's records too.
  expect(asked[0]).toBe('rpc/my_spaces');
  expect(asked).not.toContain('account_records');
});

test('changes still waiting on the phone go up before the cards are read', async ({ page }) => {
  const api = await trainer(page);
  const asked = watch(page, api);
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();

  // At once: the edit's own sync is still a moment away.
  await openClients(page);
  await expect.poll(() => asked).toContain('rpc/shared_check_ins');
  expect(asked).toContain('rpc/push_records');
  expect(asked.indexOf('rpc/push_records')).toBeLessThan(asked.indexOf('rpc/shared_check_ins'));
});

test("one client who can't be read shows without a summary; the others show as usual", async ({ page }) => {
  const api = await trainer(page);
  await addElsewhere(page, api, 'ann', { joined: true });
  const bob = await addElsewhere(page, api, 'bob', { joined: true });
  await addElsewhere(page, api, 'cat', { joined: true });
  await page.route(recordsOf(bob), (route) => route.abort());

  await openClients(page);
  await expect(cards(page)).toHaveText([/^ann.*nothing logged in 4 weeks.*no current program/, /^bob.*couldn't load$/, /^cat.*nothing logged in 4 weeks.*no current program/]);
  await expect(page.getByRole('button', { name: /^bob: / })).toBeEnabled();
});

test('offline, the last known clients are shown at once, without summaries', async ({ page, context }) => {
  const api = await trainer(page);
  await addElsewhere(page, api, 'ann', { joined: true });
  await openClients(page);
  await expect(page.getByRole('button', { name: /^ann: nothing logged/ })).toBeVisible();
  await leave(page);

  await context.setOffline(true);
  const asked = watch(page, api);
  await openClients(page);
  // Well before a failing request would have given up.
  await expect(page.getByRole('button', { name: /^ann: couldn't load/ })).toBeEnabled({ timeout: 2000 });
  await expect(cards(page)).toHaveCount(1);
  expect(asked).toEqual([]);
});

test("a list of clients that arrives late isn't shown to the next account", async ({ page }) => {
  const calls = server(page);
  const api = await trainer(page);
  await addElsewhere(page, api, 'ann');
  const held: Route[] = [];
  const mySpaces = `${api}/rest/v1/rpc/my_spaces`;
  await page.route(mySpaces, (route) => (held.length ? route.continue() : void held.push(route)));

  await openClients(page);
  await expect.poll(() => held.length).toBe(1);
  // Sign out and in as someone else without loading the page again, so the request lives on.
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'sign out' }).click();
  await page.getByLabel('email').fill(uniqueEmail('other'));
  await page.getByRole('button', { name: 'email me a code' }).click();
  await page.getByLabel('code from the email').fill('123456');
  await page.getByRole('button', { name: 'sign in' }).click();
  await page.getByRole('button', { name: /i'm a trainer/ }).click();
  await expect(page.getByRole('button', { name: 'switch' })).toBeVisible();
  // The new account's own syncs would put its list back over a late one.
  await calls.settled();

  const late = page.waitForResponse(mySpaces);
  await held[0]!.continue();
  await (await late).finished();
  await page.getByRole('button', { name: 'switch' }).click();
  const sheet = page.getByRole('dialog', { name: 'switch' });
  await expect(sheet.getByRole('button', { name: '+ add a client' })).toBeVisible();
  await expect(sheet.getByRole('button', { name: /ann/ })).toHaveCount(0);
});

test("cards fill in from the top, so one that can be tapped doesn't move; the other orders wait for all", async ({ page }) => {
  const api = await trainer(page);
  await addElsewhere(page, api, 'cat');
  const bob = await addElsewhere(page, api, 'bob');
  await addElsewhere(page, api, 'ann');
  const held: Route[] = [];
  await page.route(recordsOf(bob), (route) => void held.push(route));

  await openClients(page);
  // Everyone is listed by name at once. Cat's records are in, but cat waits for bob above.
  const ann = page.getByRole('button', { name: /^ann: / });
  await expect(ann).toBeEnabled();
  await expect(cards(page)).toHaveText([/^ann/, /^bob.*loading/, /^cat.*loading/]);
  await expect(page.getByRole('button', { name: 'bob, loading' })).toBeDisabled();
  await expect(page.getByRole('button', { name: 'cat, loading' })).toBeDisabled();
  await expect(page.getByRole('button', { name: 'refresh' })).toBeDisabled();
  const top = (await ann.boundingBox())!.y;

  await page.getByRole('radio', { name: 'needs attention' }).click();
  await expect(page.getByText('loading your clients… 2 of 3')).toBeVisible();
  await expect(page.getByRole('list', { name: 'clients' })).toHaveCount(0);
  await page.getByRole('radio', { name: 'by name' }).click();

  await page.unroute(recordsOf(bob));
  for (const route of held) await route.continue();
  await expect(cards(page)).toHaveText([/^ann.*hasn't joined/, /^bob.*hasn't joined/, /^cat.*hasn't joined/]);
  await expect(page.getByRole('button', { name: 'refresh' })).toBeEnabled();
  expect((await ann.boundingBox())!.y).toBe(top);
  await page.getByRole('radio', { name: 'quietest' }).click();
  await expect(cards(page)).toHaveText([/^ann/, /^bob/, /^cat/]);
});

test('a shown space deleted elsewhere goes when the overview learns of it, so nothing more is made in it', async ({ page }) => {
  const calls = server(page);
  const api = await trainer(page);
  const ann = await addClientHere(page, api, 'ann');
  await calls.settled();
  await call(page, `${api}/rest/v1/rpc/delete_space`, { p_space: ann.id }, await tokenOf(page));

  await openClients(page);
  await expect(page.getByText('no clients yet')).toBeVisible();
  await leave(page);
  await expect(page.getByRole('button', { name: 'create a program' })).toBeVisible();
  await expect(page.getByRole('button', { name: /^showing ann/ })).toHaveCount(0);
  // Made after that, it's the trainer's own, and the sync that follows the edit leaves it.
  const sync = page.waitForResponse((r) => r.url().endsWith('/rpc/my_spaces'));
  await createFromTemplate(page);
  await sync;
  await calls.settled();
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
});

test('a client who joins elsewhere shows as joined on the account tab too', async ({ page }) => {
  const calls = server(page);
  const api = await trainer(page);
  const ann = await addClientHere(page, api, 'ann');
  await calls.settled();
  await join(page, api, ann.invite_code);

  await openClients(page);
  await expect(page.getByRole('button', { name: /^ann: nothing logged/ })).toBeVisible();
  await page.evaluate(() => void (location.hash = '#/sync'));
  await expect(page.getByRole('button', { name: 'remove client' })).toBeEnabled();
  await expect(page.getByRole('button', { name: /^invite code / })).toHaveCount(0);
});

for (const locks of [true, false]) {
  test(`a sign-in in another tab takes the last account's clients off this one (${locks ? 'queued' : 'without Web Locks'})`, async ({ page, context }) => {
    if (!locks) await context.addInitScript(() => {
      Object.defineProperty(navigator, 'locks', { value: undefined });
    });
    const calls = server(page);
    const api = await trainer(page);
    await addElsewhere(page, api, 'ann');
    // A sync of this account's that's held partway.
    const held: Route[] = [];
    const accountRecords = `${api}/rest/v1/account_records?*`;
    await page.route(accountRecords, (route) => void held.push(route));
    await page.getByRole('button', { name: 'account', exact: true }).click();
    await page.getByRole('button', { name: 'sync now' }).click();
    await expect.poll(() => held.length).toBe(1);
    await openClients(page);
    await expect(page.getByRole('button', { name: /^ann: / })).toBeVisible();

    const other = await context.newPage();
    await stubGoogle(other);
    await other.goto('/#/sync');
    const release = async () => {
      await page.unroute(accountRecords);
      for (const route of held) await route.continue();
    };
    // With Web Locks the second tab cannot finish startup until the held
    // sync completes. Without them, keep the old response until after sign-in.
    if (locks) {
      await expect.poll(() => other.evaluate(async () =>
        (await navigator.locks.query()).pending?.some(lock => lock.name === 'workout-guy:sync'),
      )).toBe(true);
      await release();
    }
    await other.getByRole('button', { name: 'sign out' }).click();
    await expect(other.getByRole('button', { name: 'email me a code' })).toBeVisible();
    // The next account's list can't be had here: nothing may stand in for it.
    await page.route(`${api}/rest/v1/rpc/my_spaces`, (route) => route.abort());
    await expect(page.getByRole('button', { name: /^ann/ })).toHaveCount(0);
    const email = uniqueEmail('other');
    await signIn(other, email, 'trainer');

    if (!locks) await release();
    await calls.settled();
    await expect(page.getByRole('button', { name: /^ann/ })).toHaveCount(0);
    await page.evaluate(() => void (location.hash = '#/sync'));
    await expect(page.getByText(email)).toBeVisible();
    await page.getByRole('button', { name: 'switch' }).click();
    const sheet = page.getByRole('dialog', { name: 'switch' });
    await expect(sheet.getByRole('button', { name: '+ add a client' })).toBeVisible();
    await expect(sheet.getByRole('button', { name: /ann/ })).toHaveCount(0);
  });
}

/** Opens the clients overview and leaves again with its list still on the way; gives the way to answer it. */
async function openAndLeave(page: Page, api: string, goOn: () => Promise<unknown>) {
  const mySpaces = `${api}/rest/v1/rpc/my_spaces`;
  const held: Route[] = [];
  await page.route(mySpaces, (route) => (held.length ? route.continue() : void held.push(route)));
  await openClients(page);
  await expect.poll(() => held.length).toBe(1);
  await goOn();
  return async () => {
    const answered = page.waitForResponse(mySpaces);
    await held[0]!.continue();
    await (await answered).finished();
  };
}

test('a shown space deleted elsewhere still goes if the overview is left before its list arrives', async ({ page }) => {
  const calls = server(page);
  const api = await trainer(page);
  const ann = await addClientHere(page, api, 'ann');
  await calls.settled();
  await call(page, `${api}/rest/v1/rpc/delete_space`, { p_space: ann.id }, await tokenOf(page));

  const answer = await openAndLeave(page, api, async () => {
    await leave(page);
    await expect(page.getByRole('button', { name: /^showing ann/ })).toBeVisible();
  });
  await answer();
  await expect(page.getByRole('button', { name: /^showing ann/ })).toHaveCount(0);
  const sync = page.waitForResponse((r) => r.url().endsWith('/rpc/my_spaces'));
  await createFromTemplate(page);
  await sync;
  await calls.settled();
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
});

test('a client who joins elsewhere still shows as joined if the overview is left before its list arrives', async ({ page }) => {
  const calls = server(page);
  const api = await trainer(page);
  const ann = await addClientHere(page, api, 'ann');
  await calls.settled();
  await join(page, api, ann.invite_code);

  const answer = await openAndLeave(page, api, async () => {
    await page.evaluate(() => void (location.hash = '#/sync'));
    await expect(page.getByRole('button', { name: 'remove client' })).toBeDisabled();
  });
  await answer();
  await expect(page.getByRole('button', { name: 'remove client' })).toBeEnabled();
  await expect(page.getByRole('button', { name: /^invite code / })).toHaveCount(0);
});

test('offline with an expired session, the last known clients are still shown at once', async ({ page, context }) => {
  const api = await trainer(page);
  await addElsewhere(page, api, 'ann', { joined: true });
  await openClients(page);
  await expect(page.getByRole('button', { name: /^ann: nothing logged/ })).toBeVisible();
  await leave(page);

  await context.setOffline(true);
  await page.evaluate(() => {
    const key = Object.keys(localStorage).find((k) => k.endsWith('-auth-token'))!;
    const session = JSON.parse(localStorage.getItem(key)!) as { expires_at: number };
    localStorage.setItem(key, JSON.stringify({ ...session, expires_at: Math.floor(Date.now() / 1000) - 3600 }));
  });
  await openClients(page);
  // Renewing the session would be retried for many seconds first.
  await expect(page.getByRole('button', { name: /^ann: couldn't load/ })).toBeVisible({ timeout: 3000 });
});
