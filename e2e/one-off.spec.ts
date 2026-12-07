import { expect, stubGoogle, test } from './fixtures';
import { signIn, uniqueEmail } from './helpers';

test("a client logs a one-off workout outside any program, it marks the calendar and reaches the trainer, and a second starts like it", async ({ browser }) => {
  test.setTimeout(60_000); // two accounts, two syncs
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(trainerContext);
  await stubGoogle(clientContext);
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();

  // A trainer adds a client and hasn't written them a program yet.
  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('ben');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();

  await signIn(client, uniqueEmail('ben'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByText("your trainer hasn't added a program yet")).toBeVisible();

  // Ben trains anyway: a one-off, named, started blank.
  await client.getByRole('button', { name: '＋ one-off' }).click();
  const sheet = client.getByRole('dialog', { name: 'one-off workout' });
  await sheet.getByLabel('name').fill('hotel gym');
  await expect(sheet.getByRole('radio', { name: /^blank/ })).toHaveAttribute('aria-checked', 'true');
  await sheet.getByRole('button', { name: '▶ start workout' }).click();
  await expect(client.getByRole('timer', { name: 'workout timer' })).toBeVisible();
  await expect(client.getByRole('heading', { level: 1 })).toHaveText('hotel gym');
  await expect(client.getByText('one-off workout', { exact: true })).toBeVisible();
  // Nothing to end until there's an exercise.
  await expect(client.getByRole('button', { name: 'end workout' })).toHaveCount(0);

  // He types an exercise and logs a set of it.
  await client.getByRole('button', { name: '+ add exercise' }).click();
  const add = client.getByRole('dialog', { name: 'add exercise' });
  await expect(add.getByText('keep it in this workout')).toHaveCount(0);
  await add.getByLabel('name').fill('goblet squat');
  await client.getByRole('button', { name: 'add to workout' }).click();
  await expect(client.getByRole('heading', { name: 'goblet squat' })).toBeVisible();
  await client.getByRole('button', { name: 'increase weight' }).click();
  await client.getByRole('button', { name: 'increase reps' }).click();
  await client.getByRole('button', { name: '✓ set complete' }).click();
  await expect(client.getByRole('button', { name: 'set 1' })).toContainText('5 lb × 1');
  await client.getByRole('button', { name: 'back', exact: true }).click();

  // Ending it marks today, like any workout, and the calendar names it.
  await client.getByRole('button', { name: 'end workout' }).click();
  await expect(client.getByRole('status')).toContainText('workout done');
  await expect(client.getByLabel('1 workout', { exact: true })).toBeVisible();
  // It isn't a program.
  await expect(client.getByText("your trainer hasn't added a program yet")).toBeVisible();
  await client.getByRole('button', { name: 'calendar', exact: true }).last().click();
  await expect(client.getByText('1 workout this month')).toBeVisible();
  await expect(client.getByRole('button', { name: 'edit hotel gym' })).toContainText('one-off');
  // And it's in his history.
  await client.getByRole('button', { name: 'progress', exact: true }).click();
  await expect(client.getByRole('button', { name: /goblet squat/ })).toBeVisible();

  // It syncs: the trainer's server takes a client's one-off.
  await client.goto('/#/sync');
  await expect(client.getByText('nothing waiting')).toBeVisible();
  await trainer.goto('/#/sync');
  await trainer.getByRole('button', { name: 'sync now' }).click();
  await trainer.getByRole('button', { name: 'calendar', exact: true }).last().click();
  await expect(trainer.getByRole('button', { name: 'edit hotel gym' })).toContainText('one-off');

  // Another like it: the same exercises, ready to log. Discarding it leaves no trace.
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await client.getByRole('button', { name: '＋ one-off' }).click();
  await sheet.getByRole('radio', { name: /^same as hotel gym/ }).click();
  await expect(sheet.getByLabel('name')).toHaveValue('hotel gym');
  await sheet.getByRole('button', { name: '▶ start workout' }).click();
  await expect(client.getByRole('button', { name: /goblet squat/ })).toBeVisible();
  await client.getByRole('button', { name: 'discard workout' }).click();
  await expect(client.getByRole('status')).toContainText('workout discarded');
  await expect(client.getByLabel('1 workout', { exact: true })).toBeVisible();
});
