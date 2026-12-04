import { describe, expect, it } from 'vitest';
import { historyFor, quickFills, searchHistories, weightIn } from './history';
import type { ExerciseHistory, Session } from './stats';

const session = (date: number, sets: Session['sets'], extra: Partial<Session> = {}): Session => ({
  date,
  programId: 'p',
  programName: 'block',
  week: 1,
  sets,
  volume: 0,
  ...extra,
});

const squat: ExerciseHistory = {
  key: 'back squat',
  name: 'back squat',
  metric: 'weight_reps',
  unit: 'lb',
  sessions: [session(1, [{ weight: 205, reps: 3 }], { top: { weight: 205, reps: 3 } }), session(2, [{ weight: 185, reps: 5 }], { top: { weight: 185, reps: 5 } })],
};

describe('history while writing a program', () => {
  it('finds an exercise by its name, as the progress tab groups them', () => {
    const all = new Map([[squat.key, squat]]);
    expect(historyFor(all, 'Back  Squat', 'weight_reps')).toBe(squat);
    expect(historyFor(all, 'front squat', 'weight_reps')).toBeUndefined();
    expect(historyFor(all, '  ', 'weight_reps')).toBeUndefined();
  });

  it('offers the last top set and the best ever, in the unit being written', () => {
    expect(quickFills(squat, 'lb')).toEqual([
      { label: 'last 185 × 5', weight: 185, reps: 5 },
      { label: 'best 205 × 3', weight: 205, reps: 3 },
    ]);
    // In kilograms, to the half kilo.
    expect(quickFills(squat, 'kg').map((f) => f.weight)).toEqual([84, 93]);
    expect(weightIn(100, 'kg', 'lb')).toBe(220);
  });

  it('offers the last set only once when it was the best', () => {
    const once = { ...squat, sessions: [squat.sessions[1]!] };
    expect(quickFills(once, 'lb')).toEqual([{ label: 'last 185 × 5', weight: 185, reps: 5 }]);
  });

  it('offers reps or time for exercises without weight', () => {
    const plank: ExerciseHistory = {
      key: 'plank',
      name: 'plank',
      metric: 'time',
      unit: 'lb',
      sessions: [session(1, [{ time: 90 }], { longest: 90 }), session(2, [{ time: 60 }], { longest: 60 })],
    };
    expect(quickFills(plank, 'lb')).toEqual([
      { label: 'last 60s', time: 60 },
      { label: 'best 90s', time: 90 },
    ]);
  });

  it('searches by name, most recently trained first', () => {
    const front: ExerciseHistory = { ...squat, key: 'front squat', name: 'front squat', sessions: [session(5, [])] };
    const row: ExerciseHistory = { ...squat, key: 'row', name: 'row', sessions: [session(9, [])] };
    expect(searchHistories([squat, front, row], 'squat').map((h) => h.name)).toEqual(['front squat', 'back squat']);
    expect(searchHistories([squat, front, row], '', 2).map((h) => h.name)).toEqual(['row', 'front squat']);
  });
});
