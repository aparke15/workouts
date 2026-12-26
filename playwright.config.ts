import { createHash } from 'node:crypto';
import { defineConfig } from '@playwright/test';

// Each checkout gets its own four ports (e2e/serve.ts), worked out from its path, so worktrees can
// run the browser tests at the same time. On shared ports a run fails, or worse, finds another
// worktree's servers already up and tests that worktree's build. Set E2E_PORT to choose the first.
const PORT = Number(process.env['E2E_PORT']
  ?? 20_000 + (createHash('sha256').update(import.meta.dirname).digest().readUInt32BE() % 2500) * 4);
const APP = `http://localhost:${PORT}`;
// A second build without sync (everything stays on the phone), for e2e/local/.
const LOCAL_ONLY = `http://localhost:${PORT + 1}`;

export default defineConfig({
  testDir: './e2e',
  timeout: 45_000,
  // Syncing a whole program to the fake server can take more than the default 5s on a busy machine.
  expect: { timeout: 10_000 },
  use: {
    baseURL: APP,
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
  webServer: {
    command: `node e2e/serve.ts ${PORT}`,
    url: `http://localhost:${PORT + 3}`,
    reuseExistingServer: !process.env.CI,
    timeout: 180_000,
  },
});
