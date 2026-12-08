import { describe, expect, it } from 'vitest';
import { DEFAULT_PLATES, barOf, barWeight, guessBar, loadFor, plateSetFor, usesBar, warmupRamp } from './plates';

const lb = DEFAULT_PLATES.lb;
const kg = DEFAULT_PLATES.kg;

describe('loadFor', () => {
  it('loads the worked examples', () => {
    expect(loadFor(135, lb)).toEqual({ kind: 'exact', perSide: [45] });
    expect(loadFor(185, lb)).toEqual({ kind: 'exact', perSide: [45, 25] });
    expect(loadFor(45, lb)).toEqual({ kind: 'exact', perSide: [] });
    expect(loadFor(40, lb)).toEqual({ kind: 'underBar', bar: 45 });
    expect(loadFor(137.5, lb)).toEqual({ kind: 'nearest', below: { total: 135, perSide: [45] }, above: { total: 140, perSide: [45, 2.5] } });
    expect(loadFor(100, kg)).toEqual({ kind: 'exact', perSide: [25, 15] });
    expect(loadFor(61, kg)).toEqual({ kind: 'nearest', below: { total: 60, perSide: [20] }, above: { total: 62.5, perSide: [20, 1.25] } });
  });

  it('finds the fewest plates where heaviest-first would fail', () => {
    expect(loadFor(80, { bar: 20, plates: [20, 15] })).toEqual({ kind: 'exact', perSide: [15, 15] });
  });

  it('with no bar, loads plates alone, heaviest first among the fewest', () => {
    // 45 + 10 + 10 + 2.5 and 35 + 25 + 5 + 2.5 are both four plates.
    expect(loadFor(135, { bar: 0, plates: lb.plates })).toEqual({ kind: 'exact', perSide: [45, 10, 10, 2.5] });
  });

  it('uses another bar', () => {
    expect(loadFor(135, { bar: 35, plates: lb.plates })).toEqual({ kind: 'exact', perSide: [45, 5] });
    expect(loadFor(25, plateSetFor('ez', 'lb', DEFAULT_PLATES))).toEqual({ kind: 'exact', perSide: [] });
  });

  it("never drifts on 2.5s and 1.25s", () => {
    expect(loadFor(22.5, kg)).toEqual({ kind: 'exact', perSide: [1.25] });
    expect(loadFor(47.5, lb)).toEqual({ kind: 'nearest', below: { total: 45, perSide: [] }, above: { total: 50, perSide: [2.5] } });
    expect(loadFor(0.1 + 0.2 + 44.7, lb)).toEqual({ kind: 'exact', perSide: [] });
  });

  it('handles huge weights fast, and stops past the limit', () => {
    const t = performance.now();
    expect(loadFor(1000, lb)).toEqual({ kind: 'exact', perSide: [45, 45, 45, 45, 45, 45, 45, 45, 45, 45, 25, 2.5] });
    expect(loadFor(100_000, lb).kind).toBe('nearest');
    expect(performance.now() - t).toBeLessThan(500);
    const r = loadFor(100_000, lb);
    expect(r.kind === 'nearest' && r.above).toBeUndefined();
    expect(r.kind === 'nearest' && r.below?.total).toBeLessThanOrEqual(2000);
  });

  it('with no plates, only the bar loads', () => {
    expect(loadFor(95, { bar: 45, plates: [] })).toEqual({ kind: 'nearest', below: { total: 45, perSide: [] } });
  });
});

describe('the bar', () => {
  it('guesses from the name and the library', () => {
    expect(guessBar('back squat', 'weight_reps')).toBe('barbell');
    expect(guessBar('squat', 'weight_reps')).toBe('barbell');
    expect(guessBar('Bench Press', 'weight_reps')).toBe('barbell');
    expect(guessBar('overhead press', 'weight_reps')).toBe('barbell');
    expect(guessBar('romanian deadlift', 'weight_reps')).toBe('barbell');
    expect(guessBar('ez bar curl', 'weight_reps')).toBe('ez');
    expect(guessBar('trap bar deadlift', 'weight_reps')).toBe('trap');
    expect(guessBar('hex bar deadlift', 'weight_reps')).toBe('trap');
    expect(guessBar('dumbbell bench press', 'weight_reps')).toBe('none');
    expect(guessBar('leg press', 'weight_reps')).toBe('none');
    expect(guessBar('hack squat', 'weight_reps')).toBe('none');
    expect(guessBar('bulgarian split squat', 'weight_reps')).toBe('none');
    expect(guessBar('bicep curl', 'weight_reps')).toBe('none');
    expect(guessBar('jump squats', 'time')).toBe('none');
  });

  it('keeps what was chosen', () => {
    expect(barOf({ name: 'leg press', metric: 'weight_reps', bar: 'barbell' })).toBe('barbell');
    expect(barOf({ name: 'squat', metric: 'weight_reps', bar: 'none' })).toBe('none');
    expect(barOf({ name: 'squat', metric: 'reps_only', bar: 'barbell' })).toBe('none');
  });

  it('shows plates only for a weight on a bar, not a weight per side', () => {
    expect(usesBar({ name: 'barbell squat', metric: 'weight_reps' })).toBe(true);
    expect(usesBar({ name: 'dumbbell bench press', metric: 'weight_reps' })).toBe(false);
    expect(usesBar({ name: 'leg press', metric: 'weight_reps' })).toBe(false);
    expect(usesBar({ name: 'squat', metric: 'weight_reps' })).toBe(true);
    expect(usesBar({ name: 'squat', metric: 'weight_reps', perSide: { weight: true } })).toBe(false);
  });

  it('weighs the bar in the exercise unit', () => {
    const plates = { lb: { bar: 35, plates: lb.plates }, kg };
    expect(barWeight('barbell', 'lb', plates)).toBe(35);
    expect(barWeight('barbell', 'kg', plates)).toBe(20);
    expect(barWeight('ez', 'kg', plates)).toBe(10);
    expect(barWeight('trap', 'lb', plates)).toBe(55);
    expect(barWeight('none', 'lb', plates)).toBe(0);
  });
});

describe('warmupRamp', () => {
  it('ramps up to 225 lb, each step rounded down to a load', () => {
    expect(warmupRamp(225, lb)).toEqual([
      { weight: 45, reps: 10, perSide: [] },
      { weight: 110, reps: 5, perSide: [25, 5, 2.5] },
      { weight: 155, reps: 3, perSide: [45, 10] },
      { weight: 190, reps: 1, perSide: [45, 25, 2.5] },
    ]);
  });

  it('drops steps that land on the bar or an earlier step', () => {
    expect(warmupRamp(65, lb)).toEqual([
      { weight: 45, reps: 10, perSide: [] },
      { weight: 55, reps: 1, perSide: [5] },
    ]);
  });

  it('has nothing for work at or under the bar', () => {
    expect(warmupRamp(40, lb)).toEqual([]);
    expect(warmupRamp(45, lb)).toEqual([]);
  });

  it('works in kilograms and on another bar', () => {
    expect(warmupRamp(100, kg).map((w) => [w.weight, w.reps, w.perSide])).toEqual([
      [20, 10, []],
      [50, 5, [15]],
      [70, 3, [25]],
      [85, 1, [25, 5, 2.5]],
    ]);
    expect(warmupRamp(135, { bar: 35, plates: lb.plates }).map((w) => w.weight)).toEqual([35, 65, 90, 110]);
  });

  it('never reaches the work weight', () => {
    for (const work of [50, 47.5, 95, 100, 137.5, 315, 405]) {
      const ramp = warmupRamp(work, lb);
      expect(ramp.every((w) => w.weight < work)).toBe(true);
      expect(ramp.map((w) => w.weight)).toEqual([...new Set(ramp.map((w) => w.weight))].sort((a, b) => a - b));
    }
  });
});
