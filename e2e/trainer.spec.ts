import { expect, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/*
 * Phase 23, a trainer's workflow: a tagged library.
 */

test('a trainer tags programs in their library and filters by a tag', async ({ page }) => {
  await signIn(page, uniqueEmail('coach'), 'trainer');
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  // No tags yet: no filter.
  await expect(page.getByRole('radiogroup', { name: 'filter by tag' })).toHaveCount(0);

  // Two copies of it wait under inactive.
  for (const name of ['beginner block', 'hypertrophy block']) {
    await page.getByRole('button', { name: 'program options' }).click();
    await page.getByRole('button', { name: 'duplicate' }).click();
    await page.getByRole('dialog', { name: 'duplicate' }).getByLabel('name').fill(name);
    await page.getByRole('dialog', { name: 'duplicate' }).getByRole('button', { name: 'save' }).click();
  }
  const inactive = page.getByRole('list', { name: 'inactive' });
  await expect(inactive.getByRole('button', { name: /beginner block/ })).toBeVisible();
  await expect(inactive.getByRole('button', { name: /hypertrophy block/ })).toBeVisible();

  // Tag one: typed tags are cleaned up.
  await inactive.getByRole('button', { name: /hypertrophy block/ }).click();
  await inactive.getByRole('button', { name: 'options', exact: true }).click();
  await page.getByRole('button', { name: 'tags', exact: true }).click();
  const sheet = page.getByRole('dialog', { name: 'tags: hypertrophy block' });
  await expect(sheet).toContainText('clients never see them');
  await sheet.getByLabel('new tag').fill('  Hypertrophy ');
  await sheet.getByRole('button', { name: 'add' }).click();
  await sheet.getByLabel('new tag').fill('upper body');
  await sheet.getByRole('button', { name: 'add' }).click();
  await expect(sheet.getByRole('button', { name: '✓ hypertrophy' })).toHaveAttribute('aria-pressed', 'true');
  await sheet.getByRole('button', { name: '✓ upper body' }).click(); // untoggled
  await expect(sheet.getByRole('button', { name: 'upper body' })).toHaveAttribute('aria-pressed', 'false');
  await sheet.getByRole('button', { name: 'done' }).click();

  // The filter: "all", and each tag still on a program with its count.
  const filter = page.getByRole('radiogroup', { name: 'filter by tag' });
  await expect(filter.getByRole('radio')).toHaveText(['all', 'hypertrophy 1']);
  await filter.getByRole('radio', { name: /hypertrophy/ }).click();
  await expect(inactive.getByRole('button', { name: /hypertrophy block/ })).toBeVisible();
  await expect(inactive.getByRole('button', { name: /beginner block/ })).toHaveCount(0);
  // The current program always shows.
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await filter.getByRole('radio', { name: 'all' }).click();
  await expect(inactive.getByRole('button', { name: /beginner block/ })).toBeVisible();
});
