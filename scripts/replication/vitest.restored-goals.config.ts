import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: { include: ['src/sync/restored-goals.check.ts'], testTimeout: 30_000 },
});
