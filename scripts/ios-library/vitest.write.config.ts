import { resolve } from 'node:path';
import { defineConfig } from 'vitest/config';

/* pnpm ios:library: runs scripts/ios-library/ios-library.test.ts in write mode (see ios/README.md, "Offline exercise library"). */
export default defineConfig({
  root: resolve(import.meta.dirname, '../..'),
  test: {
    include: ['scripts/ios-library/ios-library.test.ts'],
    environment: 'node',
    env: { IOS_LIBRARY_WRITE: '1' },
  },
});
