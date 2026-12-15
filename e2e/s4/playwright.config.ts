import { defineConfig } from '@playwright/test';

export default defineConfig({
  testDir: '.',
  testMatch: 'two-tabs.check.ts',
  outputDir: '../../test-results/s4',
  use: { browserName: 'chromium', serviceWorkers: 'block' },
});
