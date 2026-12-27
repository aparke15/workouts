import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it, vi } from 'vitest';
import { latestPerPlan } from '../../src/db/repo';
import { trainingByDay, type TrainingInput } from '../../src/domain/calendar';
import { copiedIdFor } from '../../src/domain/ids';
import { weeklySummary } from '../../src/domain/stats';
import { countedOnce, liveTraining } from '../../src/domain/training';
import type { SetLog, Workout } from '../../src/domain/types';

// Exercise the same two reads as loadStatsInput and trainingByDay. The calendar
// deliberately sees all live logs, whereas Progress takes one winner per plan.
it('records how web counts shared training after keeping both copies', () => {
  const zone = 'America/New_York';
  vi.stubEnv('TZ', zone);
  try {
    const now = Date.parse('2026-12-22T17:00:00Z');
    const tomorrow = now + 86_400_000;
    const copy = (id: string) => copiedIdFor(id, 'a123456789');
    const other = (id: string) => copiedIdFor(id, 'b123456789');
    const nested = (id: string) => other(copy(id));
    const original = (id: string) => id;
    type Side = typeof original;
    const sides = [original, copy, other, nested];
    const programs = sides.map(side => ({ id: side('p'), name: side('p') }));
    const days = sides.map(side => ({ id: side('d'), name: 'Push' }));
    const exercises = sides.map(side => ({ id: side('e'), dayId: side('d') }));
    const row = (side: Side) => ({ programId: side('p'), week: 1, createdAt: 1, updatedAt: 1 });
    const workout = (side: Side, overrides: Partial<Workout> = {}): Workout => ({
      ...row(side), id: side('w'), dayId: side('d'), startedAt: now - 60000,
      endedAt: now, activeMs: 60000, ...overrides,
    });
    const log = (side: Side, overrides: Partial<SetLog> = {}): SetLog => ({
      ...row(side), id: side('l'), exerciseId: side('e'), setPlanId: side('e') + ':w1:s1',
      date: now, done: true, actualReps: 6, ...overrides,
    });
    function sample(name: string, workouts: Workout[], logs: SetLog[], deleted?: string) {
      const input: TrainingInput = { programs: programs.map(p => p.id === deleted ? { ...p, deletedAt: now } : p),
        exercises, days, workouts, logs };
      const live = liveTraining(input.programs, workouts, logs);
      const stats = { workouts: countedOnce(live.workouts), logs: countedOnce(latestPerPlan(live.logs)) };
      return {
        name, ...input,
        completed: stats.logs.filter(l => l.done).map(l => l.id),
        calendar: [...trainingByDay(input)].map(([day, entries]) => ({ day, entries })),
        totals: weeklySummary(stats, 1, now)[0],
      };
    }
    const cases = [
      sample('original wins', [workout(copy, { activeMs: 30000 }), workout(original)], [log(copy), log(original)]),
      sample('original program deleted', [workout(original), workout(copy)], [log(original), log(copy)], 'p'),
      sample('nearest wins then lower id', [workout(nested), workout(other), workout(copy, { activeMs: 20000 })],
        [log(nested), log(other), log(copy)]),
      sample('done beats a skip', [], [log(original, { done: false }), log(copy)]),
      sample('new skip supersedes original log', [], [log(original), log(copy),
        log(original, { id: 'skip', updatedAt: 2, done: false })]),
      sample('finished original', [workout(original)], [log(copy)]),
      sample('finished copy', [workout(copy)], [log(original)]),
      sample('independent new training', [workout(original)], [log(copy, { id: 'fresh' })]),
      sample('different local date', [workout(copy)], [log(original, { date: tomorrow })]),
      sample('deleted rows', [workout(original, { deletedAt: 2 }), workout(copy)],
        [log(original, { deletedAt: 2 }), log(copy)]),
      sample('all finished slots stay covered', [workout(copy), workout(original)],
        [log(copy, { id: 'fresh', date: tomorrow })]),
      sample('new workout in copy', [workout(original), workout(copy, { id: 'new', endedAt: tomorrow })], []),
    ];
    expect(cases[0]!.totals).toMatchObject({ workouts: 1, sets: 1, activeMs: 60000 });
    expect(cases[1]!.completed).toEqual([copy('l')]);
    expect(cases[2]!.completed).toEqual([copy('l')]);
    const path = 'ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/device-copy.json';
    const content = JSON.stringify({ zone, now, cases }) + '\n';
    if (process.env.WRITE_DEVICE_COPY_CASES === '1') writeFileSync(path, content);
    expect(readFileSync(path, 'utf8')).toEqual(content);
  } finally {
    vi.unstubAllEnvs();
  }
});
