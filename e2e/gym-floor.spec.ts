import { expect, test } from './fixtures';
import { signIn, uniqueEmail } from './helpers';

test('the bar and plates are set once in the account settings, per unit', async ({ page }) => {
  await signIn(page, uniqueEmail('plates'));
  await page.getByRole('button', { name: 'account', exact: true }).click();
  const plates = page.getByRole('region', { name: 'plates' });
  await expect(plates.getByRole('radio', { name: 'lb' })).toHaveAttribute('aria-checked', 'true');
  await expect(plates.getByRole('button', { name: '45 lb bar' })).toHaveAttribute('aria-pressed', 'true');
  await plates.getByRole('button', { name: '35 lb bar' }).click();
  await expect(plates.getByLabel('barbell weight (lb)')).toHaveValue('35');
  await plates.getByRole('button', { name: '35 lb plates' }).click();
  await expect(plates.getByRole('button', { name: '35 lb plates' })).toHaveAttribute('aria-pressed', 'false');

  // Kilograms keep their own.
  await plates.getByRole('radio', { name: 'kg' }).click();
  await expect(plates.getByRole('button', { name: '20 kg bar' })).toHaveAttribute('aria-pressed', 'true');
  await expect(plates.getByRole('button', { name: '1.25 kg plates' })).toHaveAttribute('aria-pressed', 'true');

  await page.reload();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  const again = page.getByRole('region', { name: 'plates' });
  await expect(again.getByRole('button', { name: '35 lb bar' })).toHaveAttribute('aria-pressed', 'true');
  await expect(again.getByRole('button', { name: '35 lb plates' })).toHaveAttribute('aria-pressed', 'false');
  await expect(again.getByRole('button', { name: '45 lb plates' })).toHaveAttribute('aria-pressed', 'true');
});
