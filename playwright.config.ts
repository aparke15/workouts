import { createHash } from 'node:crypto';
import { availableParallelism } from 'node:os';
import { defineConfig } from '@playwright/test';

// Each checkout gets its own four ports (e2e/serve.ts), worked out from its path, so worktrees can
// run the browser tests at the same time. On shared ports a run fails, or worse, finds another
// worktree's servers already up and tests that worktree's build. Set E2E_PORT to choose the first.
const PORT = Number(process.env['E2E_PORT']
  ?? 20_000 + (createHash('sha256').update(import.meta.dirname).digest().readUInt32BE() % 2500) * 4);
const APP = `http://localhost:${PORT}`;
// A second build without sync (everything stays on the phone), for e2e/local/.
const LOCAL_ONLY = `http://localhost:${PORT + 1}`;

// Not CI: agents set CI=true on the desktop for fresh servers, and shouldn't get CI's workload with it.
const GITHUB = Boolean(process.env['GITHUB_ACTIONS']);
// The 3D demo sweep takes over half an hour of CPU time in software WebGL. Off GitHub, run only its
// first group unless the command names the sweep (--grep @3d) or E2E_3D=1 is set.
const sweep = GITHUB || Boolean(process.env['E2E_3D']) || process.argv.slice(2).some((arg) => /@3d|3D demos/.test(arg));

export default defineConfig({
  testDir: './e2e',
  // Every test signs in to an account of its own, so a file's tests can run side by side. A shard is
  // then a share of the tests, not of the files: by file, whichever shard got clients.spec.ts ran its
  // 13 tests one after another on one worker and took half as long again as the rest.
  fullyParallel: true,
  timeout: 45_000,
  grepInvert: sweep ? undefined : /group (?!1:)\d+:.*@3d/,
  // Half the cores (Playwright's default) is 16 browsers on a 32-thread desktop: about 9 GB, and slow
  // enough to time tests out while other agents work.
  workers: GITHUB ? undefined : Math.min(6, Math.max(1, Math.floor(availableParallelism() / 2))),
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
