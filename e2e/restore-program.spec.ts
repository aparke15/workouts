import type { Page } from '@playwright/test';
import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

/** Logs one squat set in "strength a" and ends the workout. */
async function trainOnce(page: Page) {
  await startWorkout(page, 'strength a');
  await page.getByRole('button', { name: /dumbbell back squat/ }).click();
  await page.getByLabel('weight', { exact: true }).fill('65');
  await page.getByRole('button', { name: '✓ set complete' }).click();
  await page.getByRole('button', { name: 'skip rest' }).click();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: 'end workout' }).click();
  await expect(page.getByRole('button', { name: /^strength a.*done/ })).toBeVisible();
}

/** Deletes the current program, saying yes when it asks, and waits for the undo toast to go. */
async function deleteCurrent(page: Page) {
  page.once('dialog', (d) => void d.accept());
  await page.getByRole('button', { name: 'program options' }).click();
  await page.getByRole('button', { name: 'delete', exact: true }).click();
  await expect(page.getByRole('status')).toContainText('deleted');
  await expect(page.getByRole('button', { name: 'undo' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'current program' })).toHaveCount(0);
}

test('a deleted program is restored from recently deleted, with its training, after the undo toast is gone', async ({ page }) => {
  await signIn(page, uniqueEmail('restorer'));
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await trainOnce(page);
  await deleteCurrent(page);

  await page.getByRole('button', { name: /^recently deleted/ }).click();
  const list = page.getByRole('list', { name: 'recently deleted' });
  await expect(list).toContainText('strength + cardio, 5 days');
  await list.getByRole('button', { name: 'restore strength + cardio, 5 days' }).click();
  await expect(page.getByRole('status')).toContainText('restored');

  // Back as the current program, with its finished workout; nothing is left to restore.
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await expect(page.getByRole('button', { name: /^strength a.*done/ })).toBeVisible();
  await expect(page.getByRole('button', { name: /^recently deleted/ })).toHaveCount(0);
});

test("in a client's space the trainer sees recently deleted, and the client doesn't", async ({ browser }) => {
  test.setTimeout(60_000); // two accounts and their syncs
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(trainerContext);
  await stubGoogle(clientContext);
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();

  // The trainer adds a client, which opens the client's empty space, and builds a program there.
  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('ben');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();
  await trainOnce(trainer);
  await deleteCurrent(trainer);
  await expect(trainer.getByRole('button', { name: /^recently deleted/ })).toBeVisible();

  // Ben joins: his space has the deleted program, but he can't edit programs, so no section.
  await signIn(client, uniqueEmail('ben'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByRole('button', { name: /^recently deleted/ })).toHaveCount(0);
});
