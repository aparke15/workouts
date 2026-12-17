import { expect, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

test('a new program is edited before it is created, and only becomes active if you say so', async ({ page }) => {
  await signIn(page, uniqueEmail('planner'));
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();

  // From scratch: the editor opens on a draft that isn't a program yet.
  await page.getByRole('button', { name: '+ new program' }).click();
  await page.getByLabel('name').fill('home block');
  await page.getByRole('textbox', { name: 'weeks' }).fill('4');
  await page.getByRole('button', { name: 'next: edit program' }).click();
  await expect(page.getByText('new strength program · not created yet')).toBeVisible();
  await expect(page.getByText('4 weeks')).toBeVisible();
  await page.getByRole('button', { name: '+ add day' }).click();
  const sheet = page.getByRole('dialog', { name: 'add day' });
  await sheet.getByLabel('name').fill('full body');
  await sheet.getByRole('button', { name: 'add day' }).click();
  await expect(page.getByRole('button', { name: /full body/ })).toBeVisible();

  // Leaving keeps the draft; it waits on the new program screen.
  await page.getByRole('button', { name: 'back', exact: true }).click();
  const waiting = page.getByRole('region', { name: 'not created yet' });
  await expect(waiting).toContainText('home block');
  await waiting.getByRole('button', { name: 'continue home block' }).click();

  // Created without making it active: the workout tab stays on the current program.
  const create = page.getByRole('region', { name: 'create program' });
  await expect(create).toContainText('strength + cardio, 5 days, the current strength program, moves to inactive');
  await create.getByRole('checkbox', { name: /make it my active strength program/ }).uncheck();
  await create.getByRole('button', { name: 'create program' }).click();
  await expect(page.getByRole('status')).toContainText("“home block” created. it's under inactive");
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await expect(page.getByRole('list', { name: 'inactive' }).getByRole('button', { name: /home block.*4 weeks/ })).toBeVisible();

  // From a template: rename it before creating it, and this time make it active.
  await page.getByRole('button', { name: '+ new program' }).click();
  await expect(page.getByRole('region', { name: 'not created yet' })).toHaveCount(0);
  await page.getByRole('radio', { name: 'from a template' }).click();
  await page.getByRole('button', { name: /^strength \+ cardio, 5 days/ }).click();
  await page.getByRole('button', { name: 'next: start weights' }).click();
  await page.getByRole('button', { name: /^skip/ }).click();
  await expect(page.getByText('new strength program · not created yet')).toBeVisible();
  const nameBox = page.getByLabel('name');
  await nameBox.fill('summer block');
  await nameBox.blur();
  await expect(page.getByRole('heading', { name: 'summer block' })).toBeVisible();
  await page.getByRole('button', { name: 'remove last week' }).click();
  await expect(page.getByText('5 weeks')).toBeVisible();
  await create.getByRole('button', { name: 'create program' }).click();
  await expect(page.getByRole('status')).toContainText('“summer block” created');
  await expect(page.getByText('on week 1 of 5')).toBeVisible();

  // A draft can be thrown away.
  await page.getByRole('button', { name: '+ new program' }).click();
  await page.getByLabel('name').fill('maybe later');
  await page.getByRole('button', { name: 'next: edit program' }).click();
  await expect(page.getByText('new strength program · not created yet')).toBeVisible();
  await create.getByRole('button', { name: 'discard' }).click();
  await expect(page.getByRole('heading', { name: 'new program' })).toBeVisible();
  await expect(page.getByRole('region', { name: 'not created yet' })).toHaveCount(0);
});
