import type { Browser, Page } from '@playwright/test';
import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

/** A trainer with a program from the template for a client, who has joined and has it too. */
async function trainerAndClient(browser: Browser) {
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(trainerContext);
  await stubGoogle(clientContext);
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();
  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('anna');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await expect(trainer.getByRole('button', { name: /showing anna \(client\)/ })).toBeVisible();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await expect(trainer.getByText('nothing waiting')).toBeVisible();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();

  await signIn(client, uniqueEmail('anna'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByText('on week 1 of 6')).toBeVisible();
  return { trainer, client, trainerContext, clientContext };
}

test('a trainer builds a client a program; the client logs a set and the trainer sees it', async ({ browser }) => {
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(trainerContext);
  await stubGoogle(clientContext);
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();

  // The trainer signs in and adds a client, which opens an empty space for them.
  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await expect(trainer.getByRole('region', { name: 'signed in as' })).toContainText('trainer account');
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('anna');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await expect(trainer.getByRole('button', { name: /showing anna \(client\)/ })).toBeVisible();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();
  // Shown in groups of four; typed in as shown.
  expect(code).toMatch(/^[0-9a-f]{4}(-[0-9a-f]{4}){3}$/);
  await expect(trainer.getByText(/expires in 14 days/)).toBeVisible();

  // ...and builds her program from the template, then renames it.
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();
  await trainer.getByRole('button', { name: 'program options' }).click();
  await trainer.getByRole('button', { name: 'edit program' }).click();
  const name = trainer.getByLabel('name');
  await name.fill('summer block');
  await name.blur();
  await trainer.goto('/#/sync');
  await expect(trainer.getByText('nothing waiting')).toBeVisible();

  // The client signs in and joins with the code.
  await signIn(client, uniqueEmail('anna'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  // Joined only once it says so: the space shows before its first sync is done.
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByRole('button', { name: /showing training with trainer-/ })).toBeVisible();
  await expect(client.getByText('summer block')).toBeVisible();
  await expect(client.getByText('on week 1 of 6')).toBeVisible();

  // She can look at the program but not change it.
  await client.getByRole('button', { name: 'program options' }).click();
  await client.getByRole('button', { name: 'view program' }).click();
  await expect(client.getByRole('heading', { name: 'summer block' })).toBeVisible();
  await expect(client.getByLabel('name')).toHaveCount(0);
  await expect(client.getByRole('button', { name: '+ add day' })).toHaveCount(0);

  // She logs the first squat set at goal; it syncs on its own.
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await startWorkout(client, 'strength a');
  await client.getByRole('button', { name: /dumbbell back squat/ }).click();
  await client.getByRole('button', { name: '✓ set complete' }).click();
  await expect(client.getByRole('timer', { name: 'rest timer' })).toBeVisible();
  await client.getByRole('button', { name: 'back', exact: true }).click();
  await client.getByRole('button', { name: 'end workout' }).click();
  await expect(client.getByLabel('1 workout', { exact: true })).toBeVisible();
  await client.goto('/#/sync');
  await expect(client.getByText('nothing waiting')).toBeVisible();

  // The trainer sees it.
  await trainer.getByRole('button', { name: 'sync now' }).click();
  await expect(trainer.getByText('up to date')).toBeVisible();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await trainer.getByRole('button', { name: /^strength a/ }).click();
  const squat = trainer.locator('li', { hasText: 'dumbbell back squat' });
  await expect(squat.locator('span.bg-hit')).toHaveCount(1);
  // ...her finished workout on the calendar...
  await trainer.getByRole('button', { name: 'back', exact: true }).click();
  await expect(trainer.getByLabel('1 workout', { exact: true })).toBeVisible();
  await trainer.getByText('calendar', { exact: true }).click();
  await expect(trainer.getByText('1 workout this month')).toBeVisible();
  // ...and on the clients overview, reached from the switch sheet.
  await trainer.getByText('workout', { exact: true }).click();
  await trainer.getByRole('button', { name: /showing anna \(client\)/ }).click();
  const sheet = trainer.getByRole('dialog', { name: 'switch' });
  await expect(sheet.getByRole('region', { name: 'clients' }).getByRole('button', { name: /anna/ })).toHaveAttribute('aria-current', 'true');
  await sheet.getByRole('button', { name: 'all at a glance ›' }).click();
  const anna = trainer.getByRole('button', { name: /^anna: last trained today\. doesn't share check-ins\. open$/ });
  await expect(anna).toBeVisible();
  await expect(anna).toContainText('strength · summer block');
  await expect(anna.getByRole('img', { name: /this week 1$/ })).toBeVisible();
  // ...and in her progress.
  await trainer.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(trainer.getByRole('button', { name: /dumbbell back squat.*1 session/ })).toBeVisible();
  await expect(trainer.getByRole('img', { name: /^body map, this week: most sets glutes 1, then quads 1/ })).toBeVisible();
  for (const [muscle, band] of [['quads', '1'], ['chest', '0']] as const) {
    await expect(trainer.locator(`[data-muscle="${muscle}"]`).first()).toHaveAttribute('data-band', band);
  }

  // The trainer removes her: her phone loses the program on its next sync.
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  trainer.once('dialog', (d) => void d.accept());
  await trainer.getByRole('button', { name: 'remove client' }).click();
  await expect(trainer.getByText('anna removed')).toBeVisible();
  await expect(trainer.getByRole('button', { name: /^invite code / })).not.toHaveText(code);
  await client.getByRole('button', { name: 'sync now' }).click();
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(client.getByText('summer block')).toHaveCount(0);
  await expect(client.getByText('no programs yet')).toBeVisible();
});

for (const answer of ['arrives', 'is lost'] as const) {
  test(`a client leaves their trainer, and the server's answer ${answer}: the program goes from their phone`, async ({ browser }) => {
    const { client, trainerContext, clientContext } = await trainerAndClient(browser);
    if (answer === 'is lost') {
      await client.route('**/rest/v1/rpc/depart_space', async (route) => {
        if (route.request().method() === 'POST') {
          await route.fetch();
          await route.abort();
        } else await route.continue();
      });
    }
    await client.getByRole('button', { name: 'account', exact: true }).click();
    client.once('dialog', (d) => void d.accept());
    await client.getByRole('button', { name: 'leave this trainer' }).click();
    if (answer === 'arrives') await expect(client.getByText('you left your trainer')).toBeVisible();
    await expect(client.getByRole('button', { name: 'leave this trainer' })).toHaveCount(0);
    await client.getByRole('button', { name: 'workout', exact: true }).click();
    await expect(client.getByText('no programs yet')).toBeVisible();
    await trainerContext.close();
    await clientContext.close();
  });
}

/** Opens the squat in the program, on week 2, and returns its goals. */
async function nextWeek(page: Page, open: 'edit program' | 'view program') {
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: open }).click();
  await page.getByRole('button', { name: /^strength a/ }).click();
  await page.getByRole('button', { name: /^dumbbell back squat/ }).click();
  await page.getByRole('tab', { name: '2', exact: true }).click();
  return (set: number) => page.getByRole('button', { name: new RegExp(`^set ${set}`) });
}

test('a goal the trainer sets while the client trains offline stays, and the other goals still move on', async ({ browser }) => {
  const { trainer, client, trainerContext, clientContext } = await trainerAndClient(browser);
  const planned = await nextWeek(trainer, 'edit program');
  await trainer.getByRole('button', { name: 'edit', exact: true }).click();
  const form = trainer.getByRole('dialog', { name: 'edit dumbbell back squat' });
  await form.getByLabel('start weight', { exact: true }).fill('65');
  await form.getByRole('button', { name: 'save' }).click();
  await expect(planned(1)).toContainText('65 lb');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await expect(trainer.getByText('nothing waiting')).toBeVisible();

  // Anna starts training, and loses her connection.
  await client.getByRole('button', { name: 'account', exact: true }).click();
  await client.getByRole('button', { name: 'sync now' }).click();
  await expect(client.getByText('up to date')).toBeVisible();
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await startWorkout(client, 'strength a');
  await client.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(client.getByLabel('weight', { exact: true })).toHaveValue('65');
  await clientContext.setOffline(true);

  // Her trainer sets next week's first goal by hand.
  await nextWeek(trainer, 'edit program');
  await planned(1).click();
  await trainer.getByLabel('goal weight').fill('80');
  await trainer.getByLabel('goal reps').fill('5');
  await trainer.getByRole('button', { name: 'this week only' }).click();
  await expect(planned(1)).toContainText('edited');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await expect(trainer.getByText('nothing waiting')).toBeVisible();

  // After that she does every set at the top of the range, so her phone puts next week's goals up.
  for (const set of [1, 2, 3]) await client.getByRole('region', { name: `set ${set} logger` }).getByRole('button', { name: '✓ set complete' }).click();
  await expect(client.getByText('all sets logged')).toBeVisible();
  await client.getByRole('button', { name: 'back', exact: true }).click();
  await client.getByRole('button', { name: 'end workout' }).click();
  await clientContext.setOffline(false);
  await client.getByRole('button', { name: 'account', exact: true }).click();
  await client.getByRole('button', { name: 'sync now' }).click();
  await expect(client.getByText('nothing waiting')).toBeVisible();
  await trainer.getByRole('button', { name: 'sync now' }).click();

  const hers = await nextWeek(client, 'view program');
  await nextWeek(trainer, 'edit program');
  for (const goals of [hers, planned]) {
    await expect(goals(2)).toContainText('70 lb');
    await expect(goals(1)).toContainText(/80 lb.*5 ?edited/);
  }
  await trainerContext.close();
  await clientContext.close();
});
