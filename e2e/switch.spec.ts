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

const synced = (page: Page) => expect(page.getByRole('button', { name: 'sync: synced' })).toBeVisible();

/** Opens the switch sheet from the workout tab and taps `to`. */
async function switchTo(page: Page, to: string | RegExp) {
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: /^showing / }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: to }).click();
}

/** A trainer with a program of their own and a client, ann, with "ann block". Shows ann's space. */
async function trainerWithTwoSpaces(page: Page) {
  await signIn(page, uniqueEmail('coach'), 'trainer');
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
  // An edit starts a sync on its own; it's held while it asks for ann's records (as is any
  // other sync that happens to start).
  const pulls = gate();
  await page.route('**/rest/v1/records?*', pulls.hold);
  const pulling = page.waitForRequest('**/rest/v1/records?*');
  await renameProgram(page, 'ann first');
  await pulling;
  await expect(page.getByRole('button', { name: 'sync: syncing' })).toBeVisible();

  await switchTo(page, /^my programs/);
  // While it waits, the sheet is closed and ann's program renamed.
  await page.keyboard.press('Escape');
  await renameProgram(page, 'ann meanwhile');
  pulls.release();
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
async function trainerWithClient(browser: Browser): Promise<{ trainer: Page; client: Page }> {
  const [tc, cc] = [await browser.newContext(), await browser.newContext()];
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

test("a space the account was removed from is never stored, though its first page was already on the way", async ({ browser }) => {
  const { trainer, client } = await trainerWithClient(browser);
  const up = trainer.waitForResponse((r) => r.url().includes('/rest/v1/rpc/push_records') && !!r.request().postData()?.includes('secret block'));
  await renameProgram(trainer, 'secret block');
  await up;
  await synced(trainer);

  // The client's next sync asks for the space's first page before the server has said whether
  // the client is still in it. Hold that answer, and remove the client meanwhile.
  await client.getByRole('button', { name: 'sync: synced' }).click();
  const syncNow = client.getByRole('button', { name: 'sync now' });
  await expect(syncNow).toBeEnabled();
  const spaces = gate();
  await client.route('**/rest/v1/rpc/my_spaces', spaces.hold);
  const page = client.waitForResponse(async (r) => r.url().includes('/rest/v1/records?') && (await r.text()).includes('secret block'));
  await syncNow.click();
  await page;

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
