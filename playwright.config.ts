import { defineConfig } from '@playwright/test';

const FAKE_SUPABASE = 'http://localhost:54321';
// A second build without sync (everything stays on the phone), for e2e/local/. Not 4174: that's
// often a preview run by hand.
const LOCAL_ONLY = 'http://localhost:4175';

export default defineConfig({
  testDir: './e2e',
  timeout: 45_000,
  // Syncing a whole program to the fake server can take more than the default 5s on a busy machine.
  expect: { timeout: 10_000 },
  use: {
    baseURL: 'http://localhost:4173',
    viewport: { width: 390, height: 844 },
    isMobile: true,
    hasTouch: true,
    deviceScaleFactor: 3,
    colorScheme: 'dark',
  },
  projects: [
    { name: 'sync', testIgnore: /local\// },
    { name: 'local-only', testMatch: /local\/.*\.spec\.ts/, use: { baseURL: LOCAL_ONLY } },
  ],
  webServer: [
    {
      // Stand-in Supabase running the real schema (see e2e/fake-supabase.ts).
      command: 'node e2e/fake-supabase.ts',
      url: `${FAKE_SUPABASE}/health`,
      reuseExistingServer: !process.env.CI,
    },
    {
      command: 'pnpm run build && pnpm run preview --port 4173 --strictPort',
      url: 'http://localhost:4173',
      reuseExistingServer: !process.env.CI,
      timeout: 120_000,
      env: { VITE_TURNSTILE_SITE_KEY: '', VITE_SUPABASE_URL: FAKE_SUPABASE, VITE_SUPABASE_ANON_KEY: 'fake-anon-key', VITE_GOOGLE_SIGN_IN: 'true', VITE_GOOGLE_CLIENT_ID: 'fake-client-id.apps.googleusercontent.com', VITE_CONTACT_EMAIL: 'privacy@example.test' },
    },
    {
      // Built into its own folder, so the two builds don't overwrite each other. --bypass-lock: Vite
      // otherwise refuses a second preview of the same project.
      command: 'pnpm exec vite build --outDir dist-local && pnpm exec vite preview --outDir dist-local --port 4175 --strictPort --bypass-lock',
      url: LOCAL_ONLY,
      reuseExistingServer: !process.env.CI,
      timeout: 120_000,
      env: { VITE_SUPABASE_URL: '', VITE_SUPABASE_ANON_KEY: '', VITE_CONTACT_EMAIL: 'privacy@example.test' },
    },
  ],
});
