import { expect, test } from './fixtures';

test("Google's button signs you in, checked with a one-time nonce", async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'Sign in with Google (stand-in)' }).click();
  await expect(page.getByRole('heading', { name: 'how will you use workout guy?' })).toBeVisible();
  await page.getByRole('button', { name: /for myself/ }).click();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByRole('region', { name: 'signed in as' })).toContainText(/gis-\d+-\d+@example\.test/);
});

test("a token that doesn't carry this page's nonce is refused", async ({ page }) => {
  await page.addInitScript(() => Object.assign(window, { __fakeGoogle: { badNonce: true } }));
  await page.goto('/');
  await page.getByRole('button', { name: 'Sign in with Google (stand-in)' }).click();
  await expect(page.getByRole('status')).toContainText(/nonce/i);
  await expect(page.getByRole('heading', { name: 'workout guy' })).toBeVisible();
});

test("the redirect still works, from the link under Google's button", async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: /use google's sign-in page/ }).click();
  // Back from the (stand-in) provider: the one-time code is swapped for a session and removed from the URL.
  await expect(page.getByRole('heading', { name: 'how will you use workout guy?' })).toBeVisible();
  expect(new URL(page.url()).search).toBe('');
  await page.getByRole('button', { name: /for myself/ }).click();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByRole('region', { name: 'signed in as' })).toContainText(/google-\d+-\d+@example\.test/);
  await page.reload();
  await expect(page.getByRole('region', { name: 'signed in as' })).toContainText('individual account');
});

test("if Google's script can't load, the redirect button takes its place", async ({ page }) => {
  await page.route('https://accounts.google.com/gsi/client', (route) => route.abort());
  await page.goto('/');
  await expect(page.getByRole('button', { name: 'continue with Google' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Sign in with Google (stand-in)' })).toHaveCount(0);
});

test('a cancelled or failed Google sign-in says so and tidies the address', async ({ page }) => {
  // Supabase passes a cancel on with an empty description, and calls some of its own refusals access_denied too.
  for (const [query, message] of [
    ['error=access_denied&error_description=', 'sign-in was cancelled'],
    ['error=access_denied&error_code=provider_email_needs_verification&error_description=Unverified+email+with+google', 'sign-in failed: Unverified email with google'],
  ]) {
    await page.goto(`/?${query}#${query}&sb=`);
    await expect(page.getByRole('status')).toContainText(message!);
    expect(page.url()).toBe(new URL('/', page.url()).href);
  }
});

test('coming back from Google to a blocked account says so', async ({ page }) => {
  await page.goto('/?error=access_denied&error_code=user_banned&error_description=User+is+banned');
  await expect(page.getByRole('status')).toContainText('this account is blocked. write to support@integratedsoftware.dev');
  expect(new URL(page.url()).search).toBe('');
});

test('the privacy policy is reachable signed out, under the same security headers', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('link', { name: 'privacy policy' }).click();
  await expect(page.getByRole('heading', { name: 'Privacy policy' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'support@integratedsoftware.dev' })).toHaveAttribute('href', 'mailto:support@integratedsoftware.dev');
  const res = await page.request.get('/privacy.html');
  expect(res.headers()['content-security-policy']).toContain("frame-ancestors 'none'");
  expect(res.headers()['cross-origin-opener-policy']).toBe('same-origin-allow-popups');
  // Google's button styles itself inline; scripts stay strict.
  expect(res.headers()['content-security-policy']).toMatch(/style-src [^;]*'unsafe-inline'/);
  expect(res.headers()['content-security-policy']).not.toMatch(/script-src [^;]*'unsafe-inline'/);
});

test('support is reachable signed out and signed in, and the two pages link to each other', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('link', { name: 'support', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Support', exact: true })).toBeVisible();
  await expect(page.getByRole('link', { name: 'support@integratedsoftware.dev' }).first()).toHaveAttribute('href', 'mailto:support@integratedsoftware.dev');
  await expect(page.getByRole('heading', { name: 'Delete your account' })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Suggesting exercises' })).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Export your data' })).toBeVisible();
  await page.getByRole('link', { name: 'privacy policy' }).first().click();
  await expect(page.getByRole('heading', { name: 'Privacy policy' })).toBeVisible();
  await page.getByRole('link', { name: 'support page' }).click();
  await expect(page.getByRole('heading', { name: 'Support', exact: true })).toBeVisible();

  await page.getByRole('link', { name: '← workout guy' }).click();
  await page.getByRole('button', { name: 'Sign in with Google (stand-in)' }).click();
  await page.getByRole('button', { name: /for myself/ }).click();
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await expect(page.getByRole('link', { name: 'privacy policy' })).toHaveAttribute('href', '/privacy.html');
  await page.getByRole('link', { name: 'support', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Support', exact: true })).toBeVisible();
});
