import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it, vi } from 'vitest';
import { latestPerPlan } from '../../src/db/repo';
import { liveTraining } from '../../src/domain/training';
import { weeklySummary, weekStreak } from '../../src/domain/stats';
import type { SetLog, Workout } from '../../src/domain/types';

it('records the web Progress inputs, winner rules and local Sunday weeks for Swift', () => {
  const zone = 'America/New_York';
  vi.stubEnv('TZ', zone);
  try {
    const date = Date.parse;
    const spring = date('2026-03-08T05:00Z');
    const fall = date('2026-11-01T04:00Z');
    expect(new Date(spring).getHours()).toBe(0);
    expect(new Date(fall).getHours()).toBe(0);
    const programs = [{ id: 'p', endedAt: spring }, { id: 'gone', deletedAt: spring }];
    const workouts: Workout[] = [];
    const logs: SetLog[] = [];
    function workout(endedAt: number, activeMs: number, extra: Partial<Workout> = {}) {
      workouts.push({ id: 'w' + workouts.length, programId: 'p', dayId: 'archived', week: 1,
        createdAt: 1, updatedAt: 1, startedAt: endedAt - activeMs, endedAt, activeMs, ...extra });
    }
    function log(id: string, extra: Partial<SetLog> = {}) {
      logs.push({ id, exerciseId: 'missing', setPlanId: id, programId: 'p', week: 1, date: spring,
        done: true, actualReps: 0, createdAt: 1, updatedAt: 1, ...extra });
    }
    for (let i = 1; i <= 14; i++) workout(spring - (i * 7 - 1) * 86400000, 1000);
    workout(spring - 0.5, 500);
    workout(spring, 14999.75);
    workout(spring + 40000, 15000.25);
    workout(spring, 60000, { deletedAt: spring });
    workout(spring, 60000, { programId: 'gone' });
    workout(spring, 60000, { programId: 'unlinked' });
    workout(fall - 1, 3569999);
    workout(fall, 3570000);
    workout(date('2026-11-08T04:59:59Z'), 3600000);
    log('normal');
    log('drop', { type: 'drop' });
    log('skip', { setPlanId: 'normal', done: false, updatedAt: 2 });
    log('warmup', { type: 'warmup' });
    log('old', { date: spring - 1, updatedAt: 2 });
    log('later-date', { setPlanId: 'old' });
    log('a');
    log('z', { setPlanId: 'a', done: false });
    log('zero');
    log('removed', { setPlanId: 'zero', done: false, deletedAt: spring, updatedAt: 2 });
    log('other', { setPlanId: 'drop', done: false, programId: 'gone', updatedAt: 3 });
    log('fall', { date: fall, type: 'failure' });
    log('amrap', { date: date('2026-03-15T04:00Z'), type: 'amrap' });
    const training = liveTraining(programs, workouts, logs);
    const input = { workouts: training.workouts, logs: latestPerPlan(training.logs) };
    const cases = [spring, date('2026-03-15T04:00Z'), date('2026-03-22T04:00Z'),
      fall, date('2026-11-08T05:00Z')].map(now => ({
      now, weeks: weeklySummary(input, 12, now), streak: weekStreak(input.workouts, now),
    }));
    const path = 'ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/weekly-progress.json';
    const content = JSON.stringify({ zone, programs, workouts, logs, cases }) + '\n';
    if (process.env.WRITE_WEEKLY_CASES === '1') writeFileSync(path, content);
    expect(readFileSync(path, 'utf8')).toEqual(content);
  } finally {
    vi.unstubAllEnvs();
  }
});
