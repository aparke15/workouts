import { createHash } from 'node:crypto';
import { availableParallelism } from 'node:os';
import { defineConfig } from '@playwright/test';

const CI = Boolean(process.env.CI);
// Not CI: agents set CI=true on the desktop for fresh servers, and shouldn't get CI's workload with it.
const GITHUB = Boolean(process.env.GITHUB_ACTIONS);
const args = process.argv.slice(2);

// Several checkouts often run e2e at once on one machine. Each gets its own three ports, so a run
// never fails on, or silently tests, another checkout's servers. E2E_PORT picks the first by hand.
const FIRST_PORT = Number(process.env.E2E_PORT)
  || 20_000 + (createHash('sha256').update(import.meta.dirname.toLowerCase()).digest().readUInt16BE() % 3_000) * 3;
const FAKE_SUPABASE_PORT = FIRST_PORT, SYNC_PORT = FIRST_PORT + 1, LOCAL_PORT = FIRST_PORT + 2;
const FAKE_SUPABASE = `http://localhost:${FAKE_SUPABASE_PORT}`;
const SYNC = `http://localhost:${SYNC_PORT}`;
// A second build without sync (everything stays on the phone), for e2e/local/.
const LOCAL_ONLY = `http://localhost:${LOCAL_PORT}`;

// The 3D demo sweep takes over an hour of CPU time in software WebGL. Off GitHub, run only its first
// group unless the command names the sweep (--grep @3d) or E2E_3D=1 is set.
const sweep = GITHUB || Boolean(process.env.E2E_3D) || args.some((a) => /@3d|3D demos/.test(a));

// `--project=sync` alone doesn't need the local-only build, nor the other way round.
const projects = args.flatMap((a, i) => a === '--project' ? args[i + 1] ?? [] : a.startsWith('--project=') ? a.slice(10) : []);
const needs = (project: string) => !projects.length || projects.some((p) => p === project || p.includes('*'));

export default defineConfig({
  testDir: './e2e',
  timeout: 45_000,
  grepInvert: sweep ? undefined : /group (?!1:)\d+:.*@3d/,
  // Half the cores (Playwright's default) is 16 browsers on a 32-thread desktop: about 9 GB, and slow
  // enough to time tests out while other agents work.
  workers: GITHUB ? undefined : Math.min(6, Math.max(1, Math.floor(availableParallelism() / 2))),
  // Syncing a whole program to the fake server can take more than the default 5s on a busy machine.
  expect: { timeout: 10_000 },
  use: {
    baseURL: SYNC,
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
    ...(needs('sync') ? [{
      // Stand-in Supabase running the real schema (see e2e/fake-supabase.ts).
      command: 'node e2e/fake-supabase.ts',
      url: `${FAKE_SUPABASE}/health`,
      reuseExistingServer: !CI,
      env: { FAKE_SUPABASE_PORT: String(FAKE_SUPABASE_PORT) },
    },
    {
      command: `pnpm run build && pnpm run preview --port ${SYNC_PORT} --strictPort`,
      url: SYNC,
      reuseExistingServer: !CI,
      timeout: 120_000,
      env: { VITE_TURNSTILE_SITE_KEY: '', VITE_SUPABASE_URL: FAKE_SUPABASE, VITE_SUPABASE_ANON_KEY: 'fake-anon-key', VITE_GOOGLE_SIGN_IN: 'true', VITE_GOOGLE_CLIENT_ID: 'fake-client-id.apps.googleusercontent.com', VITE_CONTACT_EMAIL: 'privacy@example.test' },
    }] : []),
    ...(needs('local-only') ? [{
      // Built into its own folder, so the two builds don't overwrite each other. --bypass-lock: Vite
      // otherwise refuses a second preview of the same project.
      command: `pnpm exec vite build --outDir dist-local && pnpm exec vite preview --outDir dist-local --port ${LOCAL_PORT} --strictPort --bypass-lock`,
      url: LOCAL_ONLY,
      reuseExistingServer: !CI,
      timeout: 120_000,
      env: { VITE_SUPABASE_URL: '', VITE_SUPABASE_ANON_KEY: '', VITE_CONTACT_EMAIL: 'privacy@example.test' },
    }] : []),
  ],
});
