import { readFileSync } from 'node:fs';
import { expect, test } from './fixtures';

const path = '/iphone-verification/';
const provider = 'https://challenges.cloudflare.com/**';

test('both web builds leave the iPhone verification page out of the offline cache', () => {
  for (const build of ['dist', 'dist-local']) {
    const worker = readFileSync(build + '/sw.js', 'utf8');
    const precache = worker.match(/precacheAndRoute\(\s*(\[[^\]]*\])/)?.[1];
    expect(precache, build).toContain('index.html');
    expect(precache, build).not.toContain('iphone-verification/');
  }
});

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

for (const outcome of ['success', 'expired', 'timeout', 'unsupported', 'error', 'load failure'] as const) {
  test(`iPhone verification sends one result to the caller on ${outcome}`, async ({ page }) => {
    await page.addInitScript(`
      window.received = [];
      const workoutVerification = { postMessage: (message) => window.received.push(message) };
      window.webkit = { messageHandlers: { workoutVerification } };
    `);
    let calls = 0;
    await page.route(provider, (route) => {
      calls++;
      if (outcome === 'load failure') return route.abort();
      return route.fulfill({ contentType: 'text/javascript', body: `
        window.turnstile = { render(selector, options) {
          document.querySelector(selector).textContent = [options.sitekey, options.theme, options.size].join(' ');
          window.finish = () => {
            if (${outcome !== 'success'}) options['${outcome}-callback']('ignore this provider detail');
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
    // All sends in finish() are synchronous. Inspect the entire sequence
    // after it returns, including any duplicate or late callbacks.
    await expect.poll(() => page.evaluate('window.received')).toEqual([...expected,
      outcome === 'success' ? { state: 'verified', token: 'first' } : { state: 'failed' },
    ]);
    expect(calls).toBe(1);
    expect(new URL(page.url()).search).toBe('');
    expect(await page.locator('input').count()).toBe(0);
  });
}
