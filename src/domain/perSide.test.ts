import { describe, expect, it } from 'vitest';
import { fmtGoal } from '../ui/format';
import { guessPerSide, perSideOf } from './perSide';
import { isValidRecord } from './validate';

describe('per side', () => {
  it('guesses the weight is per side with a dumbbell in each hand', () => {
    expect(guessPerSide('dumbbell bench press', 'weight_reps')).toEqual({ weight: true });
    expect(guessPerSide('DB row', 'weight_reps')).toEqual({ weight: true });
    expect(guessPerSide('double kettlebell clean', 'weight_reps')).toEqual({ weight: true });
    // The library says dumbbells.
    expect(guessPerSide('lateral raise', 'weight_reps')).toEqual({ weight: true });
  });

  it('leaves the weight alone with one implement, or when the library says barbell too', () => {
    expect(guessPerSide('goblet squat', 'weight_reps')).toEqual({});
    expect(guessPerSide('dumbbell pullover', 'weight_reps')).toEqual({});
    expect(guessPerSide('dumbbell hip thrust', 'weight_reps')).toEqual({});
    expect(guessPerSide('romanian deadlift', 'weight_reps')).toEqual({});
    expect(guessPerSide('back squat', 'weight_reps')).toEqual({});
  });

  it('guesses reps or time are per side one arm or leg at a time', () => {
    expect(guessPerSide('barbell bulgarian split squat', 'weight_reps')).toEqual({ amount: true });
    // The library does them with dumbbells.
    expect(guessPerSide('bulgarian split squat', 'weight_reps')).toEqual({ weight: true, amount: true });
    // One arm braced on a bench, whichever name it goes by; bent over with two dumbbells is another exercise.
    for (const name of ['one arm dumbbell row', 'dumbbell row', ' Dumbbell Rows ', 'single-arm dumbbell row']) expect(guessPerSide(name, 'weight_reps'), name).toEqual({ amount: true });
    for (const name of ['bent-over dumbbell row', 'chest-supported dumbbell row']) expect(guessPerSide(name, 'weight_reps'), name).toEqual({ weight: true });
    expect(guessPerSide('single-leg glute bridge', 'reps_only')).toEqual({ amount: true });
    expect(guessPerSide('side plank', 'time')).toEqual({ amount: true });
    expect(guessPerSide('dumbbell lunge', 'weight_reps')).toEqual({ weight: true, amount: true });
    // Jumping lunges for time switch legs: the time is the whole set.
    expect(guessPerSide('jump lunges', 'time')).toEqual({});
    expect(guessPerSide('plank', 'time')).toEqual({});
  });

  it('keeps what was chosen, and timers never are', () => {
    expect(perSideOf({ name: 'dumbbell bench press', metric: 'weight_reps', perSide: {} })).toEqual({});
    expect(perSideOf({ name: 'cable row', metric: 'weight_reps', perSide: { amount: true } })).toEqual({ amount: true });
    expect(perSideOf({ name: 'side plank', metric: 'interval', perSide: { amount: true } })).toEqual({});
  });

  it('shows "/ side" on what is per side', () => {
    const progression = { type: 'none', increment: 5, unit: 'lb' } as const;
    expect(fmtGoal({ name: 'dumbbell lunge', metric: 'weight_reps', progression }, { weight: 25, reps: 10 })).toBe('25 lb / side × 10 / side');
    expect(fmtGoal({ name: 'dumbbell bench press', metric: 'weight_reps', progression }, { weight: 50, reps: 8 })).toBe('50 lb / side × 8');
    expect(fmtGoal({ name: 'side plank', metric: 'time', progression }, { time: 30 })).toMatch(/ \/ side$/);
    expect(fmtGoal({ name: 'back squat', metric: 'weight_reps', progression }, { weight: 225, reps: 5 })).toBe('225 lb × 5');
  });

  it('syncs only a well-formed choice', () => {
    const ex = {
      id: 'e',
      programId: 'p',
      dayId: 'd',
      name: 'row',
      order: 0,
      metric: 'weight_reps',
      repRange: '8-12',
      defaultSets: 3,
      progression: { type: 'none', increment: 5, unit: 'lb' },
      restSeconds: 90,
      weekSetCounts: {},
      activeFromWeek: 1,
      createdAt: 1,
      updatedAt: 1,
    };
    expect(isValidRecord('exercises', { ...ex, perSide: { weight: true, amount: false } })).toBe(true);
    expect(isValidRecord('exercises', { ...ex, perSide: { weight: 'yes' } })).toBe(false);
    expect(isValidRecord('exercises', { ...ex, perSide: 'both' })).toBe(false);
  });
});
