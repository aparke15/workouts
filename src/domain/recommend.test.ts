import { describe, expect, it } from 'vitest';
import { normalizeName, recommendStartWeight, type LoggedSet } from './recommend';
import { parseRepRange } from './repRange';

const r812 = parseRepRange('8-12');
const r1015 = parseRepRange('10-15');
const week = (w: number, ...sets: [number, number][]): LoggedSet[] => sets.map(([weight, reps]) => ({ week: w, weight, reps, done: true }));

describe('recommendStartWeight', () => {
  it('adds the increment when every working set hit the top of the range', () => {
    const r = recommendStartWeight([...week(5, [115, 12], [115, 12]), ...week(6, [95, 12], [115, 12], [115, 12])], r812, 5);
    expect(r).toMatchObject({ kind: 'bump', weight: 120 });
    expect(r.lastWeek).toBe('wk 6: 95×12, 115×12, 115×12');
  });

  it('repeats when in range but not at the top', () => {
    expect(recommendStartWeight(week(7, [45, 8], [45, 8], [45, 8]), r812, 5)).toMatchObject({ kind: 'repeat', weight: 45 });
    // mixed weights: working weight is the most common one
    expect(recommendStartWeight(week(6, [65, 12], [65, 9], [70, 4]), r812, 5)).toMatchObject({ kind: 'repeat', weight: 65 });
  });

  it('steps back when most working sets fell under the range', () => {
    expect(recommendStartWeight(week(6, [80, 8], [80, 8], [80, 10]), r1015, 5)).toMatchObject({ kind: 'back_off', weight: 75 });
  });

  it('uses the last week with data and ignores skipped or unweighted sets', () => {
    const sets: LoggedSet[] = [...week(3, [15, 12], [15, 12]), { week: 4, weight: 20, reps: 3, done: false }, { week: 5, reps: 12, done: true }];
    expect(recommendStartWeight(sets, r812, 5)).toMatchObject({ kind: 'bump', weight: 20 });
  });

  it('has nothing to say without data', () => {
    const r = recommendStartWeight([], r812, 5);
    expect(r.kind).toBe('none');
    expect(r.weight).toBeUndefined();
  });
});

describe('normalizeName', () => {
  it('matches across spacing and case', () => {
    expect(normalizeName('Lat Pull Down')).toBe(normalizeName('lat pulldown'));
  });

  it("leaves warm-ups out of the working weight", () => {
    const warmups: LoggedSet[] = [50, 50, 50].map((weight) => ({ week: 6, weight, reps: 10, done: true, type: 'warmup' }));
    expect(recommendStartWeight([...warmups, ...week(6, [100, 12], [100, 12])], r812, 5)).toMatchObject({ kind: 'bump', weight: 105 });
  });

  it("doesn't let drop sets pull the sets in range down", () => {
    const drops: LoggedSet[] = [5, 5].map((reps) => ({ week: 6, weight: 100, reps, done: true, type: 'drop' }));
    expect(recommendStartWeight([...week(6, [100, 9]), ...drops], r812, 5)).toMatchObject({ kind: 'repeat', weight: 100 });
  });
});
