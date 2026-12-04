import { defineConfig } from '@playwright/test';

const FAKE_SUPABASE = 'http://localhost:54321';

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
      env: { VITE_SUPABASE_URL: FAKE_SUPABASE, VITE_SUPABASE_ANON_KEY: 'fake-anon-key', VITE_GOOGLE_SIGN_IN: 'true', VITE_GOOGLE_CLIENT_ID: 'fake-client-id.apps.googleusercontent.com', VITE_CONTACT_EMAIL: 'privacy@example.test' },
    },
  ],
});
