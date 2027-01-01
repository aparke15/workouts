import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

test('the exercise library: suggestions as you type, a new exercise shared for review, approved for everyone', async ({ browser }) => {
  test.setTimeout(60_000); // three accounts, two syncs
  const name = `fancy zottman curl ${Math.floor(Math.random() * 1e6)}`;
  const phone = async () => (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();

  // Someone adds an exercise mid-workout. Typing suggests ones from the library.
  const lifter = await phone();
  await signIn(lifter, uniqueEmail('lifter'));
  await createFromTemplate(lifter);
  await startWorkout(lifter, 'strength a');
  await lifter.getByRole('button', { name: '+ add exercise' }).click();
  const sheet = lifter.getByRole('dialog', { name: 'add exercise' });
  await sheet.getByLabel('name').fill('rdl');
  await sheet
    .getByRole('list', { name: 'suggestions' })
    .getByRole('button', { name: /romanian deadlift/ })
    .click();
  await expect(sheet.getByLabel('name')).toHaveValue('romanian deadlift');
  await expect(sheet.getByText('hamstrings, glutes, lower back · barbell, dumbbell')).toBeVisible();
  // Already in the library: nothing to share.
  await expect(sheet.getByRole('region', { name: 'shared exercise library' })).toHaveCount(0);

  // A jump starts with few reps, a long rest and no progression; going back to a lift takes them back.
  await sheet.getByLabel('name').fill('depth ju');
  await sheet.getByRole('list', { name: 'suggestions' }).getByRole('button', { name: /^depth jump reps/ }).click();
  await expect(sheet.getByLabel('rep range')).toHaveValue('2-3');
  await expect(sheet.getByLabel('rest seconds')).toHaveValue('180');
  await sheet.getByLabel('name').fill('rdl');
  await sheet.getByRole('list', { name: 'suggestions' }).getByRole('button', { name: /romanian deadlift/ }).click();
  await expect(sheet.getByLabel('rep range')).toHaveValue('8-12');
  await expect(sheet.getByLabel('rest seconds')).toHaveValue('90');

  // A new one: offered to the shared library, on by default.
  await sheet.getByLabel('name').fill(name);
  const share = sheet.getByRole('region', { name: 'shared exercise library' });
  await expect(share.getByRole('checkbox')).toBeChecked();
  await share.getByRole('button', { name: 'biceps' }).click();
  await share.getByRole('button', { name: 'forearms' }).click();
  // With two muscles, it asks which are main ones: the first picked, until told otherwise.
  const mains = share.getByRole('group', { name: 'main muscles' });
  await expect(mains.getByRole('button', { name: 'biceps' })).toHaveAttribute('aria-pressed', 'true');
  await mains.getByRole('button', { name: 'forearms' }).click();
  await share.getByRole('button', { name: 'dumbbell' }).click();
  await share.getByRole('button', { name: 'add a how-to (optional)' }).click();
  await share.getByLabel('how-to do it').fill('curl up palms facing up\nrotate palms down and lower slowly');
  await share.getByLabel('how-to cues').fill('keep elbows tucked\ncontrol the lower');
  await sheet.getByRole('button', { name: 'add to workout' }).click();
  await expect(lifter.getByRole('heading', { name })).toBeVisible();

  // Author sees their own pending how-to with "waiting for review".
  const pendingHowTo = lifter.getByRole('region', { name: 'how to' });
  await pendingHowTo.getByRole('button', { name: 'how to' }).click();
  await expect(pendingHowTo).toContainText('waiting for review');
  await expect(pendingHowTo).toContainText('keep elbows tucked');
  // Shared entries never get the outbound demo link.
  await expect(pendingHowTo.getByRole('link', { name: /search for a demo/ })).toHaveCount(0);

  // They see it right away, waiting for review.
  await lifter.getByRole('button', { name: 'back', exact: true }).click();
  await lifter.getByRole('button', { name: '+ add exercise' }).click();
  await sheet.getByLabel('name').fill(name.slice(0, 10));
  await expect(sheet.getByRole('list', { name: 'suggestions' }).getByRole('button', { name: new RegExp(`${name}.*waiting for review`) })).toBeVisible();

  // The library admin approves it, fixing the name's capitals and editing a cue.
  const admin = await phone();
  await signIn(admin, uniqueEmail('library-admin'));
  await admin.getByRole('button', { name: 'account', exact: true }).click();
  await expect(admin.getByRole('link', { name: 'Exercise data by RepDB (repdb.co)' })).toHaveAttribute('href', 'https://repdb.co');
  await admin.getByRole('button', { name: /review suggestions \(\d+ waiting\)/ }).click();
  const item = admin.getByRole('article', { name: `suggestion ${name}` });
  await expect(item).toContainText('suggested by 1 account');
  for (const m of ['biceps', 'forearms']) {
    await expect(item.getByRole('group', { name: 'main muscles' }).getByRole('button', { name: m })).toHaveAttribute('aria-pressed', 'true');
  }
  await expect(item.getByLabel('how-to cues')).toHaveValue('keep elbows tucked\ncontrol the lower');
  await item.getByLabel('how-to cues').fill('keep elbows pinned at your sides\nlower slowly with palms down');
  await item.getByLabel('exercise name').fill(name.replace('zottman', 'Zottman'));
  await item.getByRole('button', { name: 'approve' }).click();
  await expect(admin.getByRole('status')).toContainText('added to the library');
  await expect(item).toHaveCount(0);

  // Anyone else now finds it, with its muscles and edited how-to, and never learns who added it.
  const other = await phone();
  await signIn(other, uniqueEmail('other'));
  await createFromTemplate(other);
  await expect(other.getByText('on week 1 of 6')).toBeVisible();
  await other.getByRole('button', { name: 'account', exact: true }).click();
  await other.getByRole('button', { name: 'sync now' }).click();
  // A first sync of a whole new program takes a few seconds against the local server.
  await expect(other.getByText('up to date')).toBeVisible({ timeout: 15_000 });
  await expect(other.getByRole('button', { name: /review suggestions/ })).toHaveCount(0);
  await other.getByRole('button', { name: 'workout', exact: true }).click();
  await startWorkout(other, 'strength a');
  await other.getByRole('button', { name: '+ add exercise' }).click();
  const theirs = other.getByRole('dialog', { name: 'add exercise' });
  await theirs.getByLabel('name').fill('zottman');
  await theirs
    .getByRole('list', { name: 'suggestions' })
    .getByRole('button', { name: new RegExp(name.replace('zottman', 'Zottman')) })
    .click();
  await expect(theirs.getByText('biceps, forearms · dumbbell')).toBeVisible();
  await theirs.getByRole('button', { name: 'how to ›' }).click();
  const sharedDialog = other.getByRole('dialog', { name: /how to ·/ });
  await expect(sharedDialog).toContainText('keep elbows pinned at your sides');
  await expect(sharedDialog).not.toContainText('waiting for review');
  await expect(sharedDialog.getByRole('link', { name: /search for a demo/ })).toHaveCount(0);
});
