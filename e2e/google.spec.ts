import { expect, test } from '@playwright/test';

test('continue with Google: off to the provider and back, signed in with a clean address', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'continue with Google' }).click();

  // Back from the (stand-in) provider: the one-time code is swapped for a session and removed from the URL.
  await expect(page.getByRole('heading', { name: 'how will you use workout guy?' })).toBeVisible();
  expect(new URL(page.url()).search).toBe('');
  await page.getByRole('button', { name: /for myself/ }).click();
  await expect(page.getByText('no programs yet')).toBeVisible();

  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByRole('region', { name: 'signed in as' })).toContainText(/google-\d+-\d+@example\.test/);

  // Still signed in after a reload.
  await page.reload();
  await expect(page.getByRole('region', { name: 'signed in as' })).toContainText('individual account');
});

test('a failed Google sign-in says so and tidies the address', async ({ page }) => {
  await page.goto('/?error=access_denied&error_description=user+denied+access');
  await expect(page.getByRole('status')).toContainText('google sign-in was cancelled');
  expect(new URL(page.url()).search).toBe('');
  await expect(page.getByRole('button', { name: 'continue with Google' })).toBeVisible();
});
