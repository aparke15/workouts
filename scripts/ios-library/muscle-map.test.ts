import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it } from 'vitest';
import { latestPerPlan } from '../../src/db/repo';
import { liveTraining } from '../../src/domain/training';
import { BUILT_IN, findInLibrary } from '../../src/domain/library';
import { heatOf, lastTrainedText, readout } from '../../src/domain/bodyMap';
import { muscleLastTrained, muscleWeek, weekStart } from '../../src/domain/stats';
import type { Exercise, SetLog } from '../../src/domain/types';

// Dates are midday, away from day boundaries in the web reference and the native UTC replay.
it('replays native Progress against real web winners and muscle credits', () => {
  const date = Date.UTC(2026, 0, 13, 12);
  const programs = [{ id: 'p' }, { id: 'gone', deletedAt: date }];
  const exercises: Exercise[] = [];
  const logs: SetLog[] = [];
  function sets(name: string, count: number, extra: Partial<SetLog> = {}) {
    const id = 'e' + exercises.length;
    exercises.push({ id, programId: 'p', name, metric: 'weight_reps', deletedAt: date } as Exercise);
    for (let i = 0; i < count; i++) {
      const key = String(logs.length).padStart(3, '0');
      logs.push({ id: key, setPlanId: key, exerciseId: id, programId: 'p', date, week: 1,
        done: true, createdAt: date, updatedAt: date, ...extra });
    }
  }
  sets('dumbbell  back squat ', 3);
  sets('bench press', 9);
  sets(' Bench press ', 1, { type: 'drop' });
  sets('treadmill', 1);
  sets('90/90 hold', 1);
  sets('jump rope', 1);
  sets('depth jump', 3);
  sets('my custom move', 2);
  sets('deadlift', 1, { type: 'warmup' });
  sets('deadlift', 1, { date: date - 7 * 86400000 });
  sets('deadlift', 1, { setPlanId: 'tie' });
  sets('squat', 1, { setPlanId: 'tie', done: false });
  sets('squat', 1, { setPlanId: '000', programId: 'gone' });
  sets('squat', 1, { setPlanId: '000', deletedAt: date });
  sets('calf raise', 1, { setPlanId: 'new', updatedAt: date + 1 });
  sets('squat', 1, { setPlanId: 'new', done: false });
  const input = { exercises, logs: latestPerPlan(liveTraining(programs, [], logs).logs) };
  const find = (name: string) => findInLibrary(name, BUILT_IN);
  const week = muscleWeek(input, find, weekStart(date));
  const last = muscleLastTrained(input, find);
  const expected = { week, top: readout(week, null, 'this week'), heat: heatOf(week).map(h =>
    ({ ...h, last: lastTrainedText(last.get(h.muscle), date) })) };
  const path = 'ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/muscle-week.json';
  const content = JSON.stringify({ programs, exercises, logs, date, expected }) + '\n';
  if (process.env.WRITE_MUSCLE_CASES === '1') writeFileSync(path, content);
  expect(readFileSync(path, 'utf8')).toEqual(content);
});
