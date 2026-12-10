import { describe, expect, it } from 'vitest';
import { dayKey, trainingByDay } from './calendar';
import type { SetLog, Workout } from './types';

const T = new Date(2026, 10, 3, 9).getTime();
const H = 3600_000;
const base = { createdAt: T, updatedAt: T };
const days = [
  { id: 'd1', name: 'strength a' },
  { id: 'd2', name: 'strength b' },
];
const programs = [{ id: 'p', name: 'block' }];
const exercises = [
  { id: 'e1', dayId: 'd1' },
  { id: 'e2', dayId: 'd2' },
];
const log = (id: string, exerciseId: string, at: number, extra: Partial<SetLog> = {}): SetLog => ({
  ...base,
  id,
  programId: 'p',
  exerciseId,
  setPlanId: `plan-${id}`,
  week: 1,
  date: at,
  done: true,
  ...extra,
});
const workout = (id: string, dayId: string, end: number, extra: Partial<Workout> = {}): Workout => ({
  ...base,
  id,
  programId: 'p',
  dayId,
  week: 1,
  startedAt: end - H,
  endedAt: end,
  activeMs: H,
  ...extra,
});

describe('trainingByDay', () => {
  it('marks a finished workout on the day it ended', () => {
    const m = trainingByDay({ workouts: [workout('w', 'd1', T)], days, programs, exercises, logs: [log('a', 'e1', T - H / 2)] });
    expect(m.get(dayKey(T))).toEqual([{ id: 'w', programId: 'p', dayId: 'd1', workoutId: 'w', dayName: 'strength a', programName: 'block', week: 1, activeMs: H }]);
  });

  it('counts sets logged without a workout once per program day and week', () => {
    const logs = [log('a', 'e1', T), log('b', 'e1', T + 60_000), log('c', 'e2', T + 2 * H), log('a2', 'e1', T + 120_000, { setPlanId: 'plan-a' })];
    const day = trainingByDay({ workouts: [], days, programs, exercises, logs }).get(dayKey(T))!;
    expect(day.map((d) => [d.dayName, d.sets, d.programId, d.dayId])).toEqual([
      ['strength a', 2, 'p', 'd1'],
      ['strength b', 1, 'p', 'd2'],
    ]);
  });

  it('skips skipped and deleted sets, and sets a finished workout already covers', () => {
    const logs = [log('a', 'e1', T, { done: false }), log('b', 'e2', T, { deletedAt: T }), log('c', 'e1', T + 3 * 86400_000)];
    const m = trainingByDay({ workouts: [workout('w', 'd1', T)], days, programs, exercises, logs });
    expect([...m.values()].flat().map((d) => d.id)).toEqual(['w']);
  });

  it('ignores deleted workouts', () => {
    expect(trainingByDay({ workouts: [workout('w', 'd1', T, { deletedAt: T })], days, programs, exercises, logs: [] }).size).toBe(0);
  });

  it("leaves out a deleted program's workouts and sets", () => {
    const gone = [{ id: 'p', name: 'block', deletedAt: T }];
    expect(trainingByDay({ workouts: [workout('w', 'd1', T)], days, programs: gone, exercises, logs: [log('a', 'e2', T)] }).size).toBe(0);
  });

  it("doesn't count warm-ups toward a day's training (worked example 7)", () => {
    const warmups = [log('a', 'e1', T, { type: 'warmup' }), log('b', 'e1', T + 60_000, { type: 'warmup' })];
    expect(trainingByDay({ workouts: [], days, programs, exercises, logs: warmups }).get(dayKey(T))).toBeUndefined();
    const mixed = [...warmups, log('c', 'e1', T + 120_000, { type: 'drop' })];
    expect(trainingByDay({ workouts: [], days, programs, exercises, logs: mixed }).get(dayKey(T))!.map((d) => d.sets)).toEqual([1]);
    const finished = trainingByDay({ workouts: [workout('w', 'd1', T)], days, programs, exercises, logs: warmups });
    expect(finished.get(dayKey(T))!.map((d) => d.id)).toEqual(['w']);
  });
});
