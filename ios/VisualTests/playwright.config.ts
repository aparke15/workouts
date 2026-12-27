import { defineConfig } from '@playwright/test';

const baseURL = 'http://127.0.0.1:4189';
export default defineConfig({
  testMatch: 'controls.web.ts',
  workers: 1,
  use: { baseURL, viewport: { width: 390, height: 844 }, deviceScaleFactor: 3,
    isMobile: true, hasTouch: true, locale: 'en-US', timezoneId: 'America/New_York',
    reducedMotion: 'reduce', serviceWorkers: 'block' },
  webServer: {
    command: 'pnpm exec vite --host 127.0.0.1 --port 4189 --strictPort',
    cwd: '../..', url: baseURL,
    env: { VITE_SUPABASE_URL: '', VITE_SUPABASE_ANON_KEY: '', VITE_GOOGLE_SIGN_IN: 'false' },
  },
});
