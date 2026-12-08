import type { Browser, Page } from '@playwright/test';
import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/*
 * Phase 23, a trainer's workflow: a tagged library, and the clients overview's flags.
 */

const DAY = 86400_000;

/** A trainer with one client, `name`, who has joined and is on the built-in template (5 days a week). */
async function trainerWithClient(browser: Browser, name: string): Promise<{ trainer: Page; client: Page }> {
  const [tc, cc] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(tc);
  await stubGoogle(cc);
  const trainer = await tc.newPage();
  const client = await cc.newPage();
  await signIn(trainer, uniqueEmail('coach'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill(name);
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();
  await trainer.goto('/#/sync');
  await expect(trainer.getByText('nothing waiting')).toBeVisible();

  await signIn(client, uniqueEmail(name));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByText('on week 1 of 6')).toBeVisible();
  return { trainer, client };
}

test('a trainer tags programs in their library and filters by a tag', async ({ page }) => {
  await signIn(page, uniqueEmail('coach'), 'trainer');
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  // No tags yet: no filter.
  await expect(page.getByRole('radiogroup', { name: 'filter by tag' })).toHaveCount(0);

  // Two copies of it wait under inactive.
  for (const name of ['beginner block', 'hypertrophy block']) {
    await page.getByRole('button', { name: 'program options' }).click();
    await page.getByRole('button', { name: 'duplicate' }).click();
    await page.getByRole('dialog', { name: 'duplicate' }).getByLabel('name').fill(name);
    await page.getByRole('dialog', { name: 'duplicate' }).getByRole('button', { name: 'save' }).click();
  }
  const inactive = page.getByRole('list', { name: 'inactive' });
  await expect(inactive.getByRole('button', { name: /beginner block/ })).toBeVisible();
  await expect(inactive.getByRole('button', { name: /hypertrophy block/ })).toBeVisible();

  // Tag one: typed tags are cleaned up.
  await inactive.getByRole('button', { name: /hypertrophy block/ }).click();
  await inactive.getByRole('button', { name: 'options', exact: true }).click();
  await page.getByRole('button', { name: 'tags', exact: true }).click();
  const sheet = page.getByRole('dialog', { name: 'tags: hypertrophy block' });
  await expect(sheet).toContainText('clients never see them');
  await sheet.getByLabel('new tag').fill('  Hypertrophy ');
  await sheet.getByRole('button', { name: 'add' }).click();
  await sheet.getByLabel('new tag').fill('upper body');
  await sheet.getByRole('button', { name: 'add' }).click();
  await expect(sheet.getByRole('button', { name: '✓ hypertrophy' })).toHaveAttribute('aria-pressed', 'true');
  await sheet.getByRole('button', { name: '✓ upper body' }).click(); // untoggled
  await expect(sheet.getByRole('button', { name: 'upper body' })).toHaveAttribute('aria-pressed', 'false');
  await sheet.getByRole('button', { name: 'done' }).click();

  // The filter: "all", and each tag still on a program with its count.
  const filter = page.getByRole('radiogroup', { name: 'filter by tag' });
  await expect(filter.getByRole('radio')).toHaveText(['all', 'hypertrophy 1']);
  await filter.getByRole('radio', { name: /hypertrophy/ }).click();
  await expect(inactive.getByRole('button', { name: /hypertrophy block/ })).toBeVisible();
  await expect(inactive.getByRole('button', { name: /beginner block/ })).toHaveCount(0);
  // The current program always shows.
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await filter.getByRole('radio', { name: 'all' }).click();
  await expect(inactive.getByRole('button', { name: /beginner block/ })).toBeVisible();
});

test("the clients overview flags a client who missed planned days last week, and sorts by who needs attention", async ({ browser }) => {
  test.setTimeout(90_000);
  const { trainer } = await trainerWithClient(browser, 'dee');

  // Today the program is brand new: nothing to judge last week by.
  await trainer.goto('/#/clients');
  const today = trainer.getByRole('button', { name: /^dee: / });
  await expect(today).toBeVisible();
  await expect(today).not.toContainText('planned days');
  await expect(today).not.toContainText('missed');

  // Two weeks on, with nothing logged since: last week's five planned days were all missed.
  const later = await trainer.context().newPage();
  await later.clock.setFixedTime(new Date(Date.now() + 14 * DAY));
  await later.goto('/#/clients');
  const dee = later.getByRole('button', { name: /^dee: / });
  await expect(dee).toContainText('last week 0/5 planned days');
  await expect(dee).toContainText('missed 5 days last week');
  await expect(dee).toHaveAccessibleName(/last week 0 of 5 planned days, by your time\..*missed 5 days last week\. open$/);
  await later.getByRole('radio', { name: 'needs attention' }).click();
  await expect(later.getByRole('list', { name: 'clients' }).getByRole('button').first()).toHaveAccessibleName(/^dee: /);
});

test('a client checks in weekly; the trainer sees it on the overview only while the client shares check-ins', async ({ browser }) => {
  test.setTimeout(90_000);
  const { trainer, client } = await trainerWithClient(browser, 'eli');
  const eli = () => trainer.getByRole('button', { name: /^eli: / });
  const refresh = async () => {
    await trainer.goto('/#/clients');
    await trainer.getByRole('button', { name: 'refresh' }).click();
  };
  await refresh();
  await expect(eli()).toContainText("doesn't share check-ins");

  // The client checks in, sharing it as they go.
  await client.getByRole('button', { name: "how's this week?" }).click();
  const sheet = client.getByRole('dialog', { name: 'weekly check-in' });
  await expect(sheet).toContainText('off: only you see your check-ins');
  await sheet.getByRole('radio', { name: 'sleep 4' }).click();
  await sheet.getByRole('radio', { name: 'soreness 2' }).click();
  await sheet.getByRole('radio', { name: 'energy 3' }).click();
  await sheet.getByLabel('anything your trainer should know').fill('left knee a bit stiff');
  await sheet.getByRole('checkbox', { name: /share my check-ins with/ }).check();
  await expect(client.getByRole('status')).toContainText('sharing your check-ins with');
  await sheet.getByRole('button', { name: 'save' }).click();
  await expect(client.getByRole('button', { name: /weekly check-in: sleep 4 · soreness 2 · energy 3\. edit/ })).toBeVisible();
  await client.goto('/#/sync');
  await expect(client.getByText('nothing waiting')).toBeVisible();

  await refresh();
  await expect(eli()).toContainText('check-in: sleep 4 · soreness 2 · energy 3');
  await expect(eli()).toContainText('left knee a bit stiff');

  // They stop sharing from the account tab: the trainer no longer sees it. The check-in stays theirs.
  await client.getByRole('checkbox', { name: /share my check-ins with/ }).uncheck();
  await expect(client.getByRole('status')).toContainText('stopped sharing your check-ins');
  await refresh();
  await expect(eli()).toContainText("doesn't share check-ins");
  await expect(eli()).not.toContainText('knee');
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(client.getByRole('button', { name: /weekly check-in: sleep 4/ })).toBeVisible();
});
