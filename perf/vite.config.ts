/*
 * The app's own production build, plus timers around the functions worth telling apart
 * (performance.measure, named `app:…`). Each is added at the end of its module while building; the
 * source isn't touched. A name that's gone fails the build.
 */
import { defineConfig, mergeConfig, type Plugin } from 'vite';
import base from '../vite.config';

const TIMED: Record<string, string[]> = {
  'src/db/repo.ts': ['regenerate', 'loadProgram', 'listPrograms', 'listRecentlyDeleted', 'migrateActiveSetting', 'logSet'],
  'src/db/stats.ts': ['loadStatsInput', 'logSetWithOutcome'],
  'src/domain/calendar.ts': ['trainingByDay'],
  'src/domain/stats.ts': ['buildHistories', 'weeklySummary', 'muscleWeek'],
  'src/domain/goals.ts': ['generatePlans'],
  'src/domain/progress.ts': ['currentWeek'],
  'src/domain/clients.ts': ['summarizeClient'],
  'src/sync/replicator.ts': ['pull', 'push'],
  'src/sync/spaceLifecycle.ts': ['clearSpace'],
  'src/sync/runner.ts': ['run', 'switchSpace', 'clientOverview', 'refreshLibrary'],
  'src/ui/screens/Progress.tsx': ['ProgressScreen'],
  'src/ui/screens/Today.tsx': ['Today'],
  'src/ui/screens/Calendar.tsx': ['CalendarScreen'],
};

function timers(): Plugin {
  const used = new Set<string>();
  return {
    name: 'perf-timers',
    enforce: 'pre',
    transform(code, id) {
      const file = Object.keys(TIMED).find((f) => id.split('?')[0]!.endsWith(`/${f}`));
      if (!file) return undefined;
      used.add(file);
      const names = TIMED[file]!;
      for (const n of names) if (!new RegExp(`^(export )?(default )?(async )?function ${n}\\b`, 'm').test(code)) this.error(`perf: no function ${n} in ${file}`);
      const wrap = `
const __timed = (name, fn) => function (...a) {
  const start = performance.now();
  const done = () => performance.measure('app:' + name, { start, end: performance.now() });
  const r = fn.apply(this, a);
  if (r && typeof r.then === 'function') r.then(done, done);
  else done();
  return r;
};
${names.map((n) => `${n} = __timed('${n}', ${n});`).join('\n')}
`;
      return { code: code + wrap, map: null };
    },
    buildEnd() {
      for (const f of Object.keys(TIMED)) if (!used.has(f)) this.warn(`perf: ${f} wasn't built`);
    },
  };
}

export default defineConfig((env) =>
  mergeConfig(typeof base === 'function' ? (base as (e: typeof env) => object)(env) : base, {
    plugins: [timers()],
    build: { outDir: 'perf/.out/dist', emptyOutDir: true, minify: process.env['PERF_NAMES'] ? false : undefined },
  }),
);
