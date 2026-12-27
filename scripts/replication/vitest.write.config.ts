import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    include: ['scripts/replication/generate.test.ts'],
    env: { REPLICATION_WRITE: '1' },
  },
});
