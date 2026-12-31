import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test("a trainer's exercise notes reach the client, and the client's workout notes reach the trainer", async ({ browser }) => {
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(trainerContext);
  await stubGoogle(clientContext);
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();

  // The trainer adds a client and builds her program.
  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('anna');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);

  // She writes cues on the squat.
  const openSquat = async () => {
    await trainer.getByRole('button', { name: 'workout', exact: true }).click();
    await trainer.getByRole('button', { name: 'program options' }).click();
    await trainer.getByRole('button', { name: 'edit program' }).click();
    await trainer.getByRole('button', { name: /^strength a/ }).click();
    await trainer.getByRole('button', { name: /dumbbell back squat/ }).click();
  };
  await openSquat();
  await trainer.getByRole('button', { name: 'edit', exact: true }).click();
  await trainer.getByRole('dialog').getByLabel('notes').fill('sit back, knees out');
  await trainer.getByRole('dialog').getByRole('button', { name: 'save' }).click();
  await expect(trainer.getByRole('region', { name: 'exercise notes' })).toContainText('sit back, knees out');
  await trainer.goto('/#/sync');
  await expect(trainer.getByText('nothing waiting')).toBeVisible();

  // The client joins and sees them while logging, then writes how it went.
  await signIn(client, uniqueEmail('anna'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByText('on week 1 of 6')).toBeVisible();
  await startWorkout(client, 'strength a');
  await client.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(client.getByRole('region', { name: 'exercise notes' })).toContainText('sit back, knees out');
  const note = client.getByLabel('workout notes');
  await note.fill('left knee felt off on the last set');
  await note.blur();
  // Saved: leaving and coming back shows it.
  await client.getByRole('button', { name: 'back', exact: true }).click();
  await client.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(client.getByLabel('workout notes')).toHaveValue('left knee felt off on the last set');
  await client.goto('/#/sync');
  await expect(client.getByText('nothing waiting')).toBeVisible();

  // The trainer sees her note on the exercise, for that week.
  await trainer.getByRole('button', { name: 'sync now' }).click();
  await expect(trainer.getByText('up to date')).toBeVisible();
  // The overview counts it as a note to answer.
  await trainer.goto('/#/clients');
  await expect(trainer.getByRole('button', { name: /^anna: / })).toContainText('1 note to answer');
  await openSquat();
  const region = trainer.getByRole('region', { name: 'workout note' });
  await expect(region).toContainText('left knee felt off on the last set');

  // The trainer can't edit it, only reply.
  await expect(region.getByRole('textbox')).toHaveCount(1);
  const reply = region.getByLabel('your reply');
  await reply.fill('drop 5 lb next week and film the set');
  await reply.blur();
  await expect(region.getByLabel('your reply')).toHaveValue('drop 5 lb next week and film the set');
  // A report starts an email to us, with nothing of theirs in it.
  await expect(region.getByRole('link', { name: 'report a problem' })).toHaveAttribute(
    'href',
    'mailto:support@integratedsoftware.dev?subject=workout%20guy%3A%20report%20a%20problem&body=what%20happened%3A%0A%0A',
  );
  await trainer.goto('/#/sync');
  await trainer.getByRole('button', { name: 'sync now' }).click();
  await expect(trainer.getByText('up to date')).toBeVisible();
  await expect(trainer.getByText('nothing waiting')).toBeVisible();
  await trainer.goto('/#/clients');
  await trainer.getByRole('button', { name: 'refresh' }).click();
  await expect(trainer.getByRole('button', { name: /^anna: / })).not.toContainText('to answer');

  // The client sees the reply under her note.
  await client.getByRole('button', { name: 'sync now' }).click();
  await expect(client.getByText('up to date')).toBeVisible();
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await client.getByRole('button', { name: /dumbbell back squat/ }).click();
  await expect(client.getByLabel('workout notes')).toHaveValue('left knee felt off on the last set');
  await expect(client.getByText('coach: drop 5 lb next week and film the set')).toBeVisible();
});
