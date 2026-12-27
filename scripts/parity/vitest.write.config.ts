import { resolve } from 'node:path';
import { defineConfig } from 'vitest/config';

/* pnpm parity:fixtures: runs scripts/parity/parity.test.ts in write mode (see fixtures/parity/README.md). */
export default defineConfig({
  root: resolve(import.meta.dirname, '../..'),
  test: {
    include: ['scripts/parity/parity.test.ts'],
    environment: 'node',
    // Each case sets process.env.TZ, which Node only honours in a process of its own.
    pool: 'forks',
    env: { PARITY_WRITE: '1' },
  },
});
