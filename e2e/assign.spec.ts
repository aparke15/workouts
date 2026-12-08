import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

test("a trainer assigns one of their own programs to a client, who gets a copy; the trainer's stays as it was", async ({ browser }) => {
  test.setTimeout(60_000); // two accounts, three syncs
  const [trainerContext, clientContext] = [await browser.newContext(), await browser.newContext()];
  await stubGoogle(trainerContext);
  await stubGoogle(clientContext);
  const trainer = await trainerContext.newPage();
  const client = await clientContext.newPage();

  // The trainer adds a client (which opens the client's empty space) and notes the invite code.
  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: '+ add a client' }).click();
  await trainer.getByLabel("client's name").fill('ben');
  await trainer.getByRole('button', { name: 'add client' }).click();
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  const code = (await trainer.getByRole('button', { name: /^invite code / }).textContent())!.trim();

  // Back in their own programs, they build one.
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: 'my programs' }).click();
  await expect(trainer.getByText('switched to my programs')).toBeVisible();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();

  // ...and assign it to ben as his current program. He has none yet.
  const assign = async (name: string, mode: 'make current' | 'queue next' | 'leave inactive', expectNote: string) => {
    await trainer.getByRole('button', { name: 'program options' }).click();
    await trainer.getByRole('button', { name: 'assign to a client' }).click();
    const sheet = trainer.getByRole('dialog', { name: 'assign to a client' });
    await expect(sheet.getByRole('checkbox', { name: /^ben/ })).toBeChecked(); // the only client
    await expect(sheet.getByRole('checkbox', { name: /keep start weights/ })).not.toBeChecked();
    await sheet.getByLabel('name').fill(name);
    await sheet.getByRole('radio', { name: mode }).click();
    await expect(sheet).toContainText(expectNote);
    await sheet.getByRole('button', { name: 'assign' }).click();
    await expect(trainer.getByRole('status')).toContainText(`“${name}” assigned to ben`);
  };
  await assign("ben's block", 'make current', 'no current strength program');

  // The trainer's own program is untouched.
  await expect(trainer.getByText('strength + cardio, 5 days')).toBeVisible();
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();

  // Ben joins and finds his copy, current and ready to start.
  await signIn(client, uniqueEmail('ben'));
  await client.getByRole('button', { name: 'join a trainer' }).click();
  await client.getByLabel('invite code').fill(code);
  await client.getByRole('button', { name: 'join', exact: true }).click();
  // Joined only once it says so: the space shows before its first sync is done.
  await expect(client.getByRole('status')).toContainText('joined your trainer');
  await expect(client.getByText("ben's block")).toBeVisible();
  await expect(client.getByText('on week 1 of 6')).toBeVisible();

  // The next block is queued after it (the trainer sees what it follows), and a mobility plan waits.
  await assign('phase 2', 'queue next', "starts when ben ends ben's block.");
  await assign('mobility', 'leave inactive', 'it waits under inactive');
  await client.getByRole('button', { name: 'account', exact: true }).click();
  await client.getByRole('button', { name: 'sync now' }).click();
  await expect(client.getByText('up to date')).toBeVisible();
  await client.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(client.getByRole('list', { name: 'queued' }).getByRole('button', { name: /phase 2.*after ben's block/ })).toBeVisible();
  await expect(client.getByRole('list', { name: 'inactive' }).getByRole('button', { name: /mobility/ })).toBeVisible();

  // Ben starts the queued one early himself; his first block moves to inactive.
  await client.getByRole('list', { name: 'queued' }).getByRole('button', { name: /phase 2/ }).click();
  await client.getByRole('button', { name: 'options', exact: true }).click();
  client.once('dialog', (d) => void d.accept());
  await client.getByRole('button', { name: 'start it now' }).click();
  await expect(client.getByRole('list', { name: 'queued' })).toHaveCount(0);
  await expect(client.getByText('phase 2', { exact: true }).first()).toBeVisible();
  await expect(client.getByRole('list', { name: 'inactive' }).getByRole('button', { name: /ben's block/ })).toBeVisible();
});

test('assigning to several clients: "all clients", a failed one stays picked to retry, the rest get theirs', async ({ browser }) => {
  test.setTimeout(60_000);
  const context = await browser.newContext();
  await stubGoogle(context);
  const trainer = await context.newPage();
  // Which space is whose, from the app's own reads of the trainer's spaces.
  const spaceOf = new Map<string, string>();
  trainer.on('response', async (r) => {
    if (!r.url().includes('/rpc/my_spaces') && !r.url().includes('/rpc/create_space')) return;
    const got = (await r.json().catch(() => null)) as unknown;
    for (const s of (Array.isArray(got) ? got : got ? [got] : []) as { id: string; name: string }[]) spaceOf.set(s.name, s.id);
  });

  await signIn(trainer, uniqueEmail('trainer'), 'trainer');
  for (const name of ['ann', 'cal']) {
    await trainer.getByRole('button', { name: 'account', exact: true }).click();
    await trainer.getByRole('button', { name: 'switch' }).click();
    await trainer.getByRole('button', { name: '+ add a client' }).click();
    await trainer.getByLabel("client's name").fill(name);
    await trainer.getByRole('button', { name: 'add client' }).click();
    await expect(trainer.getByRole('status')).toContainText(name);
  }
  await trainer.getByRole('button', { name: 'account', exact: true }).click();
  await trainer.getByRole('button', { name: 'switch' }).click();
  await trainer.getByRole('button', { name: 'my programs' }).click();
  await expect(trainer.getByText('switched to my programs')).toBeVisible();
  await trainer.getByRole('button', { name: 'workout', exact: true }).click();
  await createFromTemplate(trainer);
  await expect(trainer.getByText('on week 1 of 6')).toBeVisible();

  // Cal's space can't be reached for now.
  let calDown = true;
  await trainer.route('**/rest/v1/rpc/push_records', (route) => {
    const body = route.request().postDataJSON() as { p_space: string };
    if (calDown && body.p_space === spaceOf.get('cal')) return route.fulfill({ status: 503, contentType: 'application/json', body: JSON.stringify({ message: 'service unavailable', code: 'P0001' }) });
    return route.continue();
  });

  await trainer.getByRole('button', { name: 'program options' }).click();
  await trainer.getByRole('button', { name: 'assign to a client' }).click();
  const sheet = trainer.getByRole('dialog', { name: 'assign to a client' });
  const all = sheet.getByRole('checkbox', { name: 'all clients' });
  await expect(all).not.toBeChecked();
  await sheet.getByRole('checkbox', { name: /^ann/ }).check();
  // Some picked: neither checked nor clear.
  expect(await all.evaluate((el: HTMLInputElement) => el.indeterminate)).toBe(true);
  await all.check();
  await expect(sheet.getByRole('checkbox', { name: /^cal/ })).toBeChecked();
  await sheet.getByRole('radio', { name: 'leave inactive' }).click();
  await sheet.getByRole('button', { name: 'assign to 2 clients' }).click();

  // Ann got hers; cal's failed and stays picked, with a retry.
  await expect(trainer.getByRole('status')).toContainText('assigned to 1 of 2');
  await expect(sheet).toContainText('failed: service unavailable');
  await expect(sheet.getByRole('checkbox', { name: /^ann/ })).not.toBeChecked();
  await expect(sheet.getByLabel('assigned')).toHaveCount(1);
  await expect(sheet.getByRole('checkbox', { name: /^cal/ })).toBeChecked();
  calDown = false;
  await sheet.getByRole('button', { name: 'retry 1 client' }).click();
  await expect(trainer.getByRole('status')).toContainText('assigned to cal');
  await expect(sheet).toHaveCount(0);
});
