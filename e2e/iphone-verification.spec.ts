import { expect, test } from './fixtures';

const path = '/iphone-verification/';
const provider = 'https://challenges.cloudflare.com/**';

// Exercise the actual hosted files under the build's CSP, without a real
// widget, site key, platform account or network request to Cloudflare.
test('opening the iPhone page in a normal browser loads no app or challenge', async ({ page }) => {
  const requests: string[] = [];
  await page.route(provider, (route) => route.abort());
  page.on('request', (request) => requests.push(new URL(request.url()).pathname));
  const response = await page.goto(path);
  expect(response?.headers()['content-security-policy']).toContain("frame-ancestors 'none'");
  expect(await page.evaluate(() => 'startWorkoutVerification' in window)).toBe(false);
  expect(requests.sort()).toEqual([path, path + 'verification.css', path + 'verification.js']);
  expect(await page.evaluate(() => navigator.serviceWorker.controller)).toBeNull();
});

for (const outcome of ['success', 'expiry', 'load failure'] as const) {
  test(`iPhone verification sends one result to the caller on ${outcome}`, async ({ page }) => {
    const messages: unknown[] = [];
    await page.exposeFunction('reportResult', (message: unknown) => messages.push(message));
    await page.addInitScript(`
      window.webkit = { messageHandlers: { workoutVerification: { postMessage: window.reportResult } } };
    `);
    let calls = 0;
    await page.route(provider, (route) => {
      calls++;
      if (outcome === 'load failure') return route.abort();
      return route.fulfill({ contentType: 'text/javascript', body: `
        window.turnstile = { render(selector, options) {
          document.querySelector(selector).textContent = [options.sitekey, options.theme, options.size].join(' ');
          window.finish = () => {
            if (${outcome === 'expiry'}) options['expired-callback']();
            options.callback('first');
            options.callback('second');
            options['error-callback']('ignore this provider detail');
          };
        } };
      ` });
    });
    await page.goto(path);
    await page.evaluate(`
      window.startWorkoutVerification('synthetic', 'dark');
      window.startWorkoutVerification('duplicate', 'light');
    `);
    if (outcome !== 'load failure') {
      await expect(page.locator('#challenge')).toHaveText('synthetic dark compact');
      await page.evaluate('window.finish()');
    }
    const expected = outcome === 'load failure' ? [] : [{ state: 'ready' }];
    await expect.poll(() => messages).toEqual([...expected,
      outcome === 'success' ? { state: 'verified', token: 'first' } : { state: 'failed' },
    ]);
    expect(calls).toBe(1);
    expect(new URL(page.url()).search).toBe('');
    expect(await page.locator('input').count()).toBe(0);
  });
}
