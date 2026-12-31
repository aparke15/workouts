import { expect, test } from './fixtures';

test('Apple signs in with a hidden address, and the account tab says so instead of showing it as a name', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'Continue with Apple' }).click();
  await expect(page.getByRole('heading', { name: 'how will you use workout guy?' })).toBeVisible();
  expect(new URL(page.url()).search).toBe('');
  await page.getByRole('button', { name: /for myself/ }).click();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  const profile = page.getByRole('region', { name: 'signed in as' });
  await expect(profile).toContainText('signed in with Apple');
  await expect(profile).toContainText(/hidden\d+x\d+@privaterelay\.appleid\.com/);
  // Deleting can't end Apple's side from the web, so it says where to do that.
  await page.getByRole('button', { name: 'delete account' }).click();
  await expect(page.getByRole('link', { name: 'how to stop using Sign in with Apple' })).toHaveAttribute('href', 'https://support.apple.com/102571');
  // The stored session says it too, after a reload.
  await page.reload();
  await expect(profile).toContainText('signed in with Apple');
});

test('someone who already has an account gets back to it from the new one Apple made', async ({ page }) => {
  await page.goto('/');
  await expect(page.getByText(/already have an account\? sign in the way you did before/)).toBeVisible();
  await page.getByRole('button', { name: 'Continue with Apple' }).click();
  const notice = page.getByRole('region', { name: 'new account' });
  await expect(notice).toContainText('this is a new account');
  await notice.getByRole('button', { name: 'use my other account' }).click();
  await expect(page.getByRole('button', { name: 'email me a code' })).toBeVisible();
});

test("other sign-ins don't mention a new Apple account", async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: /use google's sign-in page/ }).click();
  await expect(page.getByRole('heading', { name: 'how will you use workout guy?' })).toBeVisible();
  await expect(page.getByRole('region', { name: 'new account' })).toHaveCount(0);
});

test("closing Apple's page says Apple, not Google", async ({ page }) => {
  await page.route('**/auth/v1/authorize?*', (route) => {
    const back = new URL(new URL(route.request().url()).searchParams.get('redirect_to')!);
    back.search = '?error=access_denied&error_description=user_cancelled_authorize';
    return route.fulfill({ status: 302, headers: { location: back.toString() } });
  });
  await page.goto('/');
  await page.getByRole('button', { name: 'Continue with Apple' }).click();
  await expect(page.getByRole('status')).toContainText('Apple sign-in was cancelled');
  await expect(page.getByRole('button', { name: 'Continue with Apple' })).toBeEnabled();
  expect(new URL(page.url()).search).toBe('');
});
