import { expect, test } from '@playwright/test';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('a trainer builds a client a program; the client logs a set and the trainer sees it', async ({ browser }) => {
  const trainer = await (await browser.newContext()).newPage();
  const client = await (await browser.newContext()).newPage();

  // The trainer signs in and adds a client, which opens an empty space for them.
  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  await trainer.getByRole('button', { name: 'programs' }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('anna');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await expect(trainer.getByText('anna (client)')).toBeVisible();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();
  expect(code).toMatch(/^[0-9a-f]{8}$/);

  // ...and builds her program from the template, then renames it.
  await createFromTemplate(trainer);
  await expect(trainer.getByText('week 1 of 6')).toBeVisible();
  await trainer.getByRole('button', { name: 'program', exact: true }).click();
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
  await expect(client.getByText(/training with trainer-/)).toBeVisible();
  await client.getByRole('button', { name: 'today' }).click();
  await expect(client.getByText('summer block · week 1 of 6')).toBeVisible();

  // She can look at the program but not change it.
  await client.getByRole('button', { name: 'program', exact: true }).click();
  await expect(client.getByRole('heading', { name: 'summer block' })).toBeVisible();
  await expect(client.getByLabel('name')).toHaveCount(0);
  await expect(client.getByRole('button', { name: '+ add day' })).toHaveCount(0);

  // She logs the first squat set at goal; it syncs on its own.
  await client.getByRole('button', { name: 'today' }).click();
  await startWorkout(client, 'strength a');
  await client.getByRole('button', { name: /dumbbell back squat/ }).click();
  await client.getByRole('button', { name: '✓ set complete' }).click();
  await expect(client.getByRole('timer', { name: 'rest timer' })).toBeVisible();
  await client.goto('/#/sync');
  await expect(client.getByText('nothing waiting')).toBeVisible();

  // The trainer sees it.
  await trainer.getByRole('button', { name: 'sync now' }).click();
  await expect(trainer.getByText('up to date')).toBeVisible();
  await trainer.getByRole('button', { name: 'today' }).click();
  await trainer.getByRole('button', { name: /^strength a/ }).click();
  const squat = trainer.locator('li', { hasText: 'dumbbell back squat' });
  await expect(squat.locator('span.bg-hit')).toHaveCount(1);
});
