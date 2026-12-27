import { describe, expect, it } from 'vitest';
import { BAND_LABELS, bodySummary, emptyReason, heatOf, lastTrainedText, readout, setBand } from './bodyMap';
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

  // A shade for every band needs no test: BodyMap reads BAND_OPACITY by band, which doesn't compile if one is missing.
  it('has a label for every band', () => {
    expect(BAND_LABELS).toHaveLength(4);
  });
});

describe('heatOf', () => {
  it('lists every muscle group, in order, but cardio and the undivided shoulders, with those that got nothing', () => {
    const w = week(['back squat', 3], ['romanian deadlift', 3], ['bench press', 4]); // worked example 1
    expect(heatOf(w).map((h) => h.muscle)).toEqual(MUSCLES.filter((m) => m !== 'cardio' && m !== 'shoulders'));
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

const cardioWeek = muscleWeek(
  { exercises: [{ id: 'r', name: 'run', metric: 'time' } as Exercise], logs: [{ id: 'l', exerciseId: 'r', date: T0, done: true } as SetLog] },
  () => ({ name: 'run', metric: 'time', muscles: ['cardio'], equipment: [] }),
  weekStart(T0),
);

const stretchWeek = muscleWeek(
  { exercises: [{ id: 's', name: 'hip stretch', metric: 'time' } as Exercise], logs: [{ id: 'l', exerciseId: 's', date: T0, done: true } as SetLog] },
  () => ({ name: 'hip stretch', metric: 'time', muscles: ['glutes'], equipment: [], stretch: true }),
  weekStart(T0),
);

const cardioAndStretchWeek = muscleWeek(
  {
    exercises: [
      { id: 'r', name: 'run', metric: 'time' } as Exercise,
      { id: 's', name: 'hip stretch', metric: 'time' } as Exercise,
    ],
    logs: [
      { id: 'l1', exerciseId: 'r', date: T0, done: true } as SetLog,
      { id: 'l2', exerciseId: 's', date: T0, done: true } as SetLog,
    ],
  },
  (n) =>
    n === 'run'
      ? { name: 'run', metric: 'time', muscles: ['cardio'], equipment: [] }
      : { name: 'hip stretch', metric: 'time', muscles: ['glutes'], equipment: [], stretch: true },
  weekStart(T0),
);

describe('emptyReason', () => {
  it('says why nothing is shaded', () => {
    expect(emptyReason(week())).toBe('none');
    expect(emptyReason(week(['my weird machine', 4]))).toBe('unknown');
    expect(emptyReason(week(['bench press', 1]))).toBeUndefined();
    expect(emptyReason(cardioWeek)).toBe('cardio');
    expect(emptyReason(stretchWeek)).toBe('stretches');
    expect(emptyReason(week(['pigeon stretch', 3]))).toBe('stretches');
    expect(emptyReason(cardioAndStretchWeek)).toBe('cardio_stretches');
  });
});

describe('readout', () => {
  it('names the muscle with the most sets when none is picked', () => {
    expect(readout(week(['dumbbell back squat', 3]), null, 'this week')).toBe('most: glutes, quads · 3 sets');
    expect(readout(week(['bench press', 3]), null, 'this week')).toBe('most: chest · 3 sets');
    // Ties sort as the list does, so the readout names the list's first rows.
    expect(readout(week(['bench press', 2], ['dumbbell back squat', 2]), null, 'this week')).toBe('most: chest, glutes +1 · 2 sets');
  });

  it('says a set in the singular, and half sets in numbers', () => {
    expect(readout(week(['dumbbell back squat', 1]), null, 'this week')).toBe('most: glutes, quads · 1 set');
    expect(readout(week(['dumbbell back squat', 1]), 'adductors', 'this week')).toMatch(/^adductors · 0\.5 sets · /);
    expect(readout(week(['bench press', 3]), 'chest', 'this week')).toBe('chest · 3 sets · bench press');
  });

  it('gives a reason when nothing has sets', () => {
    expect(readout(week(), null, 'last week')).toBe('no sets last week yet');
    expect(readout(week(['my weird machine', 4]), null, 'this week')).toBe("the library doesn't know these exercises yet");
    expect(readout(cardioWeek, null, 'this week')).toBe("only cardio this week, which isn't on the body map");
    expect(readout(stretchWeek, null, 'this week')).toBe("only stretches this week, which don't count on the body map");
    expect(readout(cardioAndStretchWeek, null, 'last week')).toBe("only cardio and stretches last week, which don't count on the body map");
  });

  it('names a picked muscle, its sets and its exercises', () => {
    const w = week(['dumbbell back squat', 3], ['walking lunge', 2]);
    expect(readout(w, 'quads', 'this week')).toBe('quads · 5 sets · dumbbell back squat, walking lunge');
  });

  it('says 0 sets for a picked muscle that has none, in any week', () => {
    expect(readout(week(['dumbbell back squat', 3]), 'hamstrings', 'this week')).toBe('hamstrings · 0 sets');
    expect(readout(week(), 'chest', 'last week')).toBe('chest · 0 sets');
    expect(readout(cardioWeek, 'quads', 'this week')).toBe('quads · 0 sets');
    expect(readout(stretchWeek, 'glutes', 'this week')).toBe('glutes · 0 sets');
  });

  it('adds when the picked muscle was last trained when given, and omits it on earlier weeks', () => {
    expect(readout(week(['dumbbell back squat', 3]), 'quads', 'this week', 'today')).toBe('quads · 3 sets · today · dumbbell back squat');
    expect(readout(week(['dumbbell back squat', 3]), 'hamstrings', 'this week', 'not yet')).toBe('hamstrings · 0 sets · not yet');
    expect(readout(week(['dumbbell back squat', 3]), 'hamstrings', 'this week', '4 days ago')).toBe('hamstrings · 0 sets · 4 days ago');
    expect(readout(week(['dumbbell back squat', 3]), 'quads', 'last week', undefined)).toBe('quads · 3 sets · dumbbell back squat');
    expect(readout(week(['dumbbell back squat', 3]), null, 'this week', 'today')).toBe('most: glutes, quads · 3 sets');
  });
});

describe('lastTrainedText', () => {
  it('says today, yesterday, N days ago, or not yet in local calendar days', () => {
    const now = new Date(2026, 0, 10, 9, 0).getTime();
    expect(lastTrainedText(undefined, now)).toBe('not yet');
    expect(lastTrainedText(new Date(2026, 0, 10, 0, 5).getTime(), now)).toBe('today');
    expect(lastTrainedText(new Date(2026, 0, 10, 10, 0).getTime(), now)).toBe('today');
    // A set from just before midnight is "yesterday" two minutes later.
    expect(lastTrainedText(new Date(2026, 0, 9, 23, 59).getTime(), new Date(2026, 0, 10, 0, 1).getTime())).toBe('yesterday');
    expect(lastTrainedText(new Date(2026, 0, 7, 20, 0).getTime(), now)).toBe('3 days ago');
  });

  it('counts calendar days across spring-forward and fall-back clock changes', () => {
    const prevTz = process.env.TZ;
    process.env.TZ = 'America/New_York';
    try {
      // Spring forward (2026-03-08 is 23 hours long): 22.5 hours apart is still yesterday.
      const beforeSpring = new Date(2026, 2, 7, 23, 30).getTime();
      const afterSpring = new Date(2026, 2, 8, 23, 0).getTime();
      expect(afterSpring - beforeSpring).toBeLessThan(86400_000);
      expect(lastTrainedText(beforeSpring, afterSpring)).toBe('yesterday');

      // Fall back (2026-11-01 is 25 hours long): 24.5 hours apart on the same calendar day is still today.
      const fallStart = new Date(2026, 10, 1, 0, 30).getTime();
      const fallEnd = new Date(2026, 10, 1, 23, 59).getTime();
      expect(fallEnd - fallStart).toBeGreaterThan(86400_000);
      expect(lastTrainedText(fallStart, fallEnd)).toBe('today');

      // Fall back across one calendar day: 25.5 hours apart is yesterday, not 2 days ago.
      const beforeFall = new Date(2026, 9, 31, 23, 0).getTime();
      const afterFall = new Date(2026, 10, 1, 23, 30).getTime();
      expect(afterFall - beforeFall).toBeGreaterThan(86400_000);
      expect(lastTrainedText(beforeFall, afterFall)).toBe('yesterday');
    } finally {
      if (prevTz === undefined) delete process.env.TZ;
      else process.env.TZ = prevTz;
    }
  });
});

describe('bodySummary', () => {
  it('names the top three and counts the rest', () => {
    expect(bodySummary(week(['bench press', 4]), 'this week')).toBe('body map, this week: most sets chest 4, then front delts 2, triceps 2; 16 muscles have none');
    expect(bodySummary(week(['my weird machine', 4]), 'last week')).toBe('body map, last week: no muscle has sets');
  });
});
