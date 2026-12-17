import { expect, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

test('a strength and a cardio program run side by side, shown by program or as one combined list', async ({ page }) => {
  await signIn(page, uniqueEmail('both'));
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();

  // A cardio program from scratch, with one day and one exercise.
  await page.getByRole('button', { name: '+ new program' }).click();
  await page.getByLabel('name').fill('easy runs');
  await page.getByRole('radiogroup', { name: 'type' }).getByRole('radio', { name: 'cardio' }).click();
  await page.getByRole('textbox', { name: 'weeks' }).fill('4');
  await page.getByRole('button', { name: 'next: edit program' }).click();
  await expect(page.getByText('new cardio program · not created yet')).toBeVisible();
  await page.getByRole('button', { name: '+ add day' }).click();
  const daySheet = page.getByRole('dialog', { name: 'add day' });
  await daySheet.getByLabel('name').fill('run day');
  await daySheet.getByRole('radio', { name: 'cardio' }).click();
  await daySheet.getByRole('button', { name: 'add day' }).click();
  await page.getByRole('button', { name: /run day/ }).click();
  await page.getByRole('button', { name: '+ add exercise' }).click();
  const exSheet = page.getByRole('dialog', { name: 'add exercise' });
  await exSheet.getByLabel('name').fill('zone 2 jog');
  await exSheet.getByRole('button', { name: 'add exercise' }).click();
  await expect(page.getByText('zone 2 jog')).toBeVisible();
  await page.getByRole('button', { name: 'back', exact: true }).click();

  // It's the first cardio program, so it runs alongside the strength one.
  const create = page.getByRole('region', { name: 'create program' });
  await expect(create).toContainText('alongside any other types');
  await expect(create.getByRole('checkbox', { name: /make it my active cardio program/ })).toBeChecked();
  await create.getByRole('button', { name: 'create program' }).click();
  await expect(page.getByRole('button', { name: 'current strength program' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'current cardio program' })).toBeVisible();
  await expect(page.getByRole('radio', { name: 'by program' })).toHaveAttribute('aria-checked', 'true');

  // Each program has its own week picker.
  await page.getByRole('group', { name: 'weeks of easy runs' }).getByRole('button', { name: 'later week' }).click();
  await expect(page.getByRole('list', { name: 'week 2 workouts' }).getByRole('button', { name: /run day/ })).toBeVisible();
  await expect(page.getByRole('list', { name: 'week 1 workouts' }).getByRole('button', { name: /strength a/ })).toBeVisible();

  // Combined: this week's workouts from both, tagged; the choice sticks.
  await page.getByRole('radio', { name: 'combined' }).click();
  const list = page.getByRole('list', { name: "this week's workouts" });
  await expect(list.getByRole('button', { name: /run day.*cardio · easy runs/ })).toBeVisible();
  await expect(list.getByRole('button', { name: /strength a.*strength · strength \+ cardio, 5 days.*up next/ })).toBeVisible();
  await page.reload();
  await expect(page.getByRole('radio', { name: 'combined' })).toHaveAttribute('aria-checked', 'true');
  await page
    .getByRole('list', { name: "this week's workouts" })
    .getByRole('button', { name: /run day/ })
    .click();
  await expect(page.getByText('easy runs · week 1 of 4')).toBeVisible();
  await expect(page.getByRole('button', { name: '▶ start workout' })).toBeVisible();

  // Skipping from the combined list comes back to it. It was the cardio program's only workout
  // this week, so that one moves on; the strength one doesn't.
  const programs = page.getByRole('list', { name: 'active programs' });
  await page.getByRole('button', { name: 'skip workout', exact: true }).click();
  await expect(page.getByRole('status')).toContainText('run day skipped');
  await expect(programs.getByRole('listitem').filter({ hasText: 'easy runs' })).toContainText('on week 2 of 4');
  await expect(programs.getByRole('listitem').filter({ hasText: 'strength + cardio, 5 days' })).toContainText('on week 1 of 6');
  // With workouts left in the week, the skipped one stays in the list, marked.
  await list.getByRole('button', { name: /^strength a/ }).click();
  await page.getByRole('button', { name: 'skip workout', exact: true }).click();
  await expect(list.getByRole('button', { name: /^strength a.*skipped/ })).toBeVisible();
  await expect(list.getByRole('button', { name: /^cardio a.*up next/ })).toBeVisible();
});
