import { describe, expect, it } from 'vitest';
import { BAND_LABELS, BAND_OPACITY, bodySummary, emptyReason, heatOf, setBand } from './bodyMap';
import { BUILT_IN, findInLibrary, MUSCLES } from './library';
import { muscleWeek, weekStart, type MuscleWeek } from './stats';
import type { Exercise, SetLog } from './types';

const T0 = new Date(2026, 0, 6, 9).getTime();

/** A week of sets, by exercise name: how many, and their type. */
function week(...sets: [name: string, count: number, type?: SetLog['type']][]): MuscleWeek {
  const exercises = sets.map(([name], i) => ({ id: `e${i}`, name, metric: 'weight_reps' }) as Exercise);
  const logs = sets.flatMap(([, count, type], i) =>
    Array.from({ length: count }, (_, k) => ({ id: `l${i}-${k}`, exerciseId: `e${i}`, date: T0, done: true, ...(type && { type }) }) as SetLog),
  );
  return muscleWeek({ exercises, logs }, (n) => findInLibrary(n, BUILT_IN), weekStart(T0));
}
const of = (w: MuscleWeek, muscle: string) => heatOf(w).find((h) => h.muscle === muscle)!;

describe('setBand', () => {
  it.each([
    [0, 0],
    [0.5, 1],
    [3.5, 1],
    [4, 2],
    [9.5, 2],
    [10, 3],
    [40, 3],
  ])('%s sets is band %s', (sets, band) => expect(setBand(sets)).toBe(band));

  it('has a label and a shade for every band', () => {
    expect(BAND_LABELS).toHaveLength(4);
    expect(BAND_OPACITY).toHaveLength(4);
  });
});

describe('heatOf', () => {
  it('lists every muscle but cardio, in order, with those that got nothing', () => {
    const w = week(['back squat', 3], ['romanian deadlift', 3], ['bench press', 4]); // worked example 1
    expect(heatOf(w).map((h) => h.muscle)).toEqual(MUSCLES.filter((m) => m !== 'cardio'));
    expect(of(w, 'chest')).toEqual({ muscle: 'chest', sets: 4, band: 2, exercises: ['bench press'] });
    expect(of(w, 'quads')).toMatchObject({ sets: 3, band: 1 });
    expect(of(w, 'triceps')).toMatchObject({ sets: 2, band: 1 });
    expect(of(w, 'calves')).toEqual({ muscle: 'calves', sets: 0, band: 0, exercises: [] });
  });

  it("has muscleWeek's numbers", () => {
    const w = week(['lat pulldown', 10], ['plank', 3]); // worked examples 2 and 3
    expect(of(w, 'lats').band).toBe(3);
    expect(of(w, 'biceps')).toMatchObject({ sets: 5, band: 2 });
    expect(of(w, 'abs')).toMatchObject({ sets: 3, band: 1 });
    expect(heatOf(w).filter((h) => h.sets > 0).map((h) => [h.muscle, h.sets]).sort()).toEqual(w.muscles.map((m) => [m.muscle, m.sets]).sort());
  });

  it('leaves warm-ups out', () => {
    expect(of(week(['bench press', 2, 'warmup'], ['bench press', 3]), 'chest').sets).toBe(3);
  });

  it('is blank for exercises the library does not know', () => {
    expect(heatOf(week(['my weird machine', 4])).every((h) => h.band === 0)).toBe(true); // worked example 4
  });
});

describe('emptyReason', () => {
  it('says why nothing is shaded', () => {
    expect(emptyReason(week())).toBe('none');
    expect(emptyReason(week(['my weird machine', 4]))).toBe('unknown');
    expect(emptyReason(week(['bench press', 1]))).toBeUndefined();
    const cardio = muscleWeek(
      { exercises: [{ id: 'r', name: 'run', metric: 'time' } as Exercise], logs: [{ id: 'l', exerciseId: 'r', date: T0, done: true } as SetLog] },
      () => ({ name: 'run', metric: 'time', muscles: ['cardio'], equipment: [] }),
      weekStart(T0),
    );
    expect(emptyReason(cardio)).toBe('cardio');
  });
});

describe('bodySummary', () => {
  it('names the top three and counts the rest', () => {
    expect(bodySummary(week(['bench press', 4]), 'this week')).toBe('body map, this week: most sets chest 4, then shoulders 2, triceps 2; 13 muscles have none');
    expect(bodySummary(week(['my weird machine', 4]), 'last week')).toBe('body map, last week: no muscle has sets');
  });
});
