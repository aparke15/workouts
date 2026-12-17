import { defineConfig } from 'vitest/config';

export default defineConfig(({ mode }) => {
  if (mode !== 'write' && mode !== 'check') throw new Error('Use --mode check or --mode write');
  return {
    test: {
      include: ['fixtures/replication/restored-goals/capture.ts'],
      env: { RESTORED_GOALS_FIXTURES: mode },
    },
  };
});
