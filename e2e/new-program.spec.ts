import { expect, test } from './fixtures';
import { createFromTemplate, signIn, startWorkout, uniqueEmail } from './helpers';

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

test('start weights for the next program are in its own unit, and leave out sets counted another way', async ({ page }) => {
  await signIn(page, uniqueEmail('next-block'));
  const create = page.getByRole('region', { name: 'create program' });
  // A one-week program with two lifts of one set each, from scratch.
  const block = async (name: string, unit: 'lb' | 'kg', perSide: boolean) => {
    await page.getByLabel('name').fill(name);
    await page.getByRole('textbox', { name: 'weeks' }).fill('1');
    await page.getByRole('button', { name: 'next: edit program' }).click();
    await page.getByRole('button', { name: '+ add day' }).click();
    const day = page.getByRole('dialog', { name: 'add day' });
    await day.getByLabel('name').fill('gym');
    await day.getByRole('button', { name: 'add day' }).click();
    await page.getByRole('button', { name: /^gym/ }).click();
    for (const [lift, weight] of [['machine press', '100'], ['cable curl', '40']] as const) {
      await page.getByRole('button', { name: '+ add exercise' }).click();
      const add = page.getByRole('dialog', { name: 'add exercise' });
      await add.getByLabel('name').fill(lift);
      await add.getByLabel('sets', { exact: true }).fill('1');
      await add.getByLabel('rep range').fill('8-12');
      if (unit === 'kg') await add.getByRole('radiogroup', { name: 'unit' }).getByRole('radio', { name: 'kg' }).click();
      await add.getByLabel('start weight', { exact: true }).fill(weight);
      await add.getByLabel('increment', { exact: true }).fill('2.5');
      if (perSide && lift === 'cable curl') await add.getByRole('checkbox', { name: /weight is per side/ }).check();
      await add.getByRole('button', { name: 'add exercise' }).click();
      await expect(add).toHaveCount(0);
    }
    await page.getByRole('button', { name: 'back', exact: true }).click();
  };

  // The next block, in kg with the curl per side, kept as a template.
  await page.getByRole('button', { name: 'create a program' }).click();
  await block('kilo block', 'kg', true);
  await create.getByRole('checkbox', { name: /make it my active strength program/ }).uncheck();
  await create.getByRole('button', { name: 'create program' }).click();
  await page.getByRole('list', { name: 'inactive' }).getByRole('button', { name: /kilo block/ }).click();
  await page.getByRole('button', { name: 'options', exact: true }).click();
  await page.getByRole('button', { name: 'save as template' }).click();
  await page.getByRole('dialog', { name: 'save as template' }).getByRole('button', { name: 'save' }).click();
  await expect(page.getByRole('dialog')).toHaveCount(0);

  // The block that gets trained, in lb: both sets at the top of the range.
  await page.getByRole('button', { name: '+ new program' }).click();
  await block('pound block', 'lb', false);
  await create.getByRole('button', { name: 'create program' }).click();
  await startWorkout(page, 'gym');
  for (const lift of ['machine press', 'cable curl']) {
    await page.getByRole('button', { name: new RegExp(lift) }).first().click();
    await page.getByRole('button', { name: '✓ set complete' }).click();
    await page.getByRole('button', { name: 'back' }).click();
  }
  await page.getByRole('button', { name: 'end workout' }).click();
  await page.getByRole('button', { name: 'end program & see the report' }).click();
  await expect(page.getByRole('heading', { name: 'report' })).toBeVisible();
  await page.getByRole('button', { name: 'back', exact: true }).click();
  await page.getByRole('button', { name: 'start next program' }).click();

  // Repeating it: nothing to convert or leave out.
  await expect(page.getByLabel('machine press start weight')).toHaveValue('102.5');
  await expect(page.getByLabel('cable curl start weight')).toHaveValue('42.5');
  await expect(page.getByText(/history converted|left out sets/)).toHaveCount(0);

  // 100 lb is 45.5 kg, and 2.5 more is 48. The curl was logged with the total weight, so it keeps its own.
  await page.getByRole('radio', { name: /kilo block/ }).click();
  await expect(page.getByLabel('machine press start weight')).toHaveValue('48');
  await expect(page.getByText('history converted to kg')).toHaveCount(1);
  await expect(page.getByLabel('cable curl start weight')).toHaveValue('40');
  await expect(page.getByText('left out sets logged with total weight')).toBeVisible();
  await expect(page.getByText('keeping 40')).toBeVisible();
  await expect(page.getByText('kg / side')).toBeVisible();
});
