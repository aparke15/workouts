import { test as base, type BrowserContext, type Page } from '@playwright/test';

/*
 * Real Google can't run in tests, so every page gets a stand-in for Google's sign-in script:
 * its button "signs in" at once, returning an unsigned ID token for our client ID carrying the
 * nonce the app gave it. e2e/fake-supabase.ts checks that nonce the way Supabase does.
 *   window.__fakeGoogle = { email?: string, badNonce?: true }  (set with page.addInitScript)
 */
const STUB = `
(() => {
  const b64 = (o) => btoa(JSON.stringify(o)).replace(/=+$/, '').replace(/\\+/g, '-').replace(/\\//g, '_');
  let cfg;
  window.google = { accounts: { id: {
    initialize(c) { cfg = c; },
    disableAutoSelect() {},
    renderButton(el) {
      const b = document.createElement('button');
      b.type = 'button';
      b.textContent = 'Sign in with Google (stand-in)';
      b.onclick = () => {
        const opts = window.__fakeGoogle || {};
        const email = opts.email || 'gis-' + Date.now() + '-' + Math.floor(Math.random() * 1e6) + '@example.test';
        const nonce = opts.badNonce ? 'not-the-right-hash' : cfg.nonce;
        const token = [b64({ alg: 'none' }), b64({ iss: 'https://accounts.google.com', aud: cfg.client_id, sub: email, email, nonce }), 'sig'].join('.');
        cfg.callback({ credential: token });
      };
      el.appendChild(b);
    },
  } } };
})();`;

/** Serves the stand-in for Google's script to a page or a whole browser context. */
export const stubGoogle = (target: Page | BrowserContext) =>
  target.route('https://accounts.google.com/gsi/client', (route) => route.fulfill({ contentType: 'text/javascript', body: STUB }));

export const test = base.extend({
  page: async ({ page }, use) => {
    await stubGoogle(page);
    await use(page);
  },
});

export { expect } from '@playwright/test';
