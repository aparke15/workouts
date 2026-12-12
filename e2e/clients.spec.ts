import type { Page, Route } from '@playwright/test';
import { expect, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/*
 * How the clients overview loads: only the list of clients is asked for before their cards, a card
 * shows when it's in without moving one that can be tapped, and one that can't be read doesn't
 * hold back the rest. (What's on a card is in trainer.spec.ts.)
 */

// Requests that go through a service worker can't be held or failed by a route.
test.use({ serviceWorkers: 'block' });

/** Makes a client space on the server, unknown to the phone until it next asks. */
async function addElsewhere(page: Page, api: string, name: string): Promise<string> {
  return page.evaluate(
    async ([api, name]) => {
      const key = Object.keys(localStorage).find((k) => k.endsWith('-auth-token'))!;
      const token = (JSON.parse(localStorage.getItem(key)!) as { access_token: string }).access_token;
      const r = await fetch(`${api}/rest/v1/rpc/create_space`, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: JSON.stringify({ p_name: name }) });
      return ((await r.json()) as { id: string }[])[0]!.id;
    },
    [api, name] as const,
  );
}

/** A signed-in trainer, settled, with no clients; gives where its server is. */
async function trainer(page: Page): Promise<string> {
  let api = '';
  let last = Date.now();
  page.on('request', (r) => {
    if (!r.url().includes('/rest/v1/')) return;
    api = new URL(r.url()).origin;
    last = Date.now();
  });
  await signIn(page, uniqueEmail('coach'), 'trainer');
  // Settled: sign-in's syncs are over once the server hasn't been asked anything for a while.
  await expect.poll(() => (api ? Date.now() - last : 0), { intervals: [100] }).toBeGreaterThan(1500);
  return api;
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
  await addElsewhere(page, api, 'ann');
  const bob = await addElsewhere(page, api, 'bob');
  await addElsewhere(page, api, 'cat');
  await page.route(recordsOf(bob), (route) => route.abort());

  await openClients(page);
  // None has joined, so only the card that failed says anything else once it does.
  await expect(cards(page)).toHaveText([/^ann.*hasn't joined yet/, /^bob/, /^cat.*hasn't joined yet/]);
  await expect(page.getByRole('button', { name: /^bob: / })).toBeEnabled();
});

test('offline, the last known clients are shown', async ({ page, context }) => {
  const api = await trainer(page);
  await addElsewhere(page, api, 'ann');
  await openClients(page);
  await expect(page.getByRole('button', { name: /^ann: / })).toBeVisible();
  await leave(page);

  await context.setOffline(true);
  await openClients(page);
  await expect(page.getByRole('button', { name: /^ann: / })).toBeEnabled();
  await expect(cards(page)).toHaveCount(1);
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
