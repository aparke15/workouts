import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { latestPerPlan } from '../../src/db/repo';
import { buildHistories, e1rm, newRecords, recordsOf, type ExerciseHistory, type Session, type StatsInput } from '../../src/domain/stats';
import { liveTraining } from '../../src/domain/training';
import { searchHistories } from '../../src/domain/history';

const directory = process.env.EXERCISE_PROGRESS_REPLAY_DIR;
const keys = ['top', 'estimatedMax', 'reps', 'time', 'rounds', 'volume'] as const;
type Measure = typeof keys[number];

function value(s: Session, key: Measure) {
  return {
    top: s.top?.weight, estimatedMax: s.best1rm, reps: s.mostReps, time: s.longest,
    rounds: s.mostRounds?.rounds, volume: s.volume || undefined,
  }[key];
}

function point(s: Session, key: Measure) {
  const n = value(s, key);
  return n === undefined ? [] : [[s.date, n, (key === 'top' ? s.top?.reps : key === 'rounds' ? s.mostRounds?.reps : 0) ?? 0, s.week]];
}

function summary(h: ExerciseHistory) {
  const r = recordsOf(h);
  const records = {
    top: r.heaviest, estimatedMax: r.best1rm, reps: r.mostReps, time: h.metric === 'interval' ? undefined : r.longest,
    rounds: r.mostRounds, volume: r.volume,
  };
  const series = Object.fromEntries(keys.map(k => [k, h.sessions.flatMap(s => point(s, k))]));
  return {
    key: h.key, name: h.name, unit: h.unit, metric: h.metric, series,
    records: keys.flatMap(k => {
      const record = records[k];
      if (!record) return [];
      const candidates = h.sessions.filter(s => s.date === record.date);
      const winner = candidates.find(s => {
        const comparable = { top: s.top, estimatedMax: { value: s.best1rm }, reps: { reps: s.mostReps },
          time: { seconds: s.longest }, rounds: s.mostRounds, volume: { value: s.volume } }[k];
        return comparable && Object.entries(comparable).every(([field, v]) => Reflect.get(record, field) === v);
      });
      expect(winner).toBeDefined();
      return [[k, point(winner!, k)[0]]];
    }),
  };
}

it('distinguishes a single, a 12-rep estimate, high reps and paired AMRAP reps', () => {
  expect(e1rm(125, 1)).toBe(125);
  expect(e1rm(95, 12)).toBe(133);
  expect(e1rm(100, 13)).toBeUndefined();
  const previous = { mostRounds: { rounds: 3, reps: 8, date: 1000 }, mostReps: { reps: 4, date: 1100 } };
  expect(newRecords('interval', previous, { rounds: 3, reps: 9 })).toEqual(['mostRounds']);
  expect(newRecords('interval', previous, { rounds: 3, reps: 8 })).toEqual([]);
  expect(newRecords('interval', previous, { reps: 5 })).toEqual(['mostReps']);
  expect(newRecords('interval', previous, { reps: 15, type: 'warmup' })).toEqual([]);
});

it.skipIf(!directory)('recomputes every native chart point and record from original web inputs', () => {
  const input: StatsInput & { summaries: unknown[] } = JSON.parse(readFileSync(join(directory!, 'progress.json'), 'utf8'));
  const { programs, exercises, logs } = input;
  const live = liveTraining(programs, [], logs);
  const histories = buildHistories({ programs, days: [], exercises, workouts: [], logs: latestPerPlan(live.logs) });
  expect(histories.size).toBe(5);
  expect(searchHistories(histories.values(), '  back   SQU').map(h => h.key)).toEqual(['back squat']);
  expect(searchHistories(histories.values(), '').map(summary)).toEqual(input.summaries);
});
