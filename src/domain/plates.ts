import { perSideOf, type PerSide } from './perSide';
import { BUILT_IN, findInLibrary } from './library';
import type { Metric, Unit } from './types';

/*
 * Loading a bar: the plates to put on each side for a weight, the nearest weights that can be
 * loaded when it can't, and a warm-up ramp up to the first work set. Plates come in unlimited
 * pairs of each size the account has (account settings); the bar is the exercise's own (a
 * barbell, an EZ bar, a trap bar, or none).
 *
 * All the maths is in hundredths, as integers, so 2.5 and 1.25 never drift.
 */

/** A unit's bar and plate sizes: one of each size, any number of pairs. */
export interface PlateSet {
  bar: number;
  plates: number[];
}

/** The bar an exercise is done with. `none`: not loaded on a bar (dumbbells, machines…): no plates shown. */
export const BARS = ['barbell', 'ez', 'trap', 'none'] as const;
export type Bar = (typeof BARS)[number];

export const BAR_LABELS: Record<Bar, string> = { barbell: 'barbell', ez: 'EZ bar', trap: 'trap bar', none: 'no bar' };

export const DEFAULT_PLATES: Record<Unit, PlateSet> = {
  lb: { bar: 45, plates: [45, 35, 25, 10, 5, 2.5] },
  kg: { bar: 20, plates: [25, 20, 15, 10, 5, 2.5, 1.25] },
};

/** The plate sizes the settings offer, per unit. */
export const PLATE_CHOICES: Record<Unit, number[]> = {
  lb: [55, 45, 35, 25, 15, 10, 5, 2.5, 1.25],
  kg: [25, 20, 15, 10, 5, 2.5, 2, 1.5, 1.25, 1, 0.5],
};

/** Common bars, for picking a bar weight quickly. */
export const COMMON_BARS: Record<Unit, number[]> = { lb: [45, 35, 15], kg: [20, 15, 10] };

/**
 * What the shaped bars weigh. A barbell weighs what the account's plate settings say (45 lb or
 * 20 kg unless changed); these are the usual weights of the others.
 */
export const BAR_WEIGHTS: Record<'ez' | 'trap', Record<Unit, number>> = {
  ez: { lb: 25, kg: 10 },
  trap: { lb: 55, kg: 25 },
};

/** Beyond this total nothing is worked out (the bar's sleeves would be full long before). */
export const MAX_TOTAL = 2000;

/** The bar's weight for an exercise in `unit`, given the account's plate settings. */
export function barWeight(bar: Bar, unit: Unit, plates: Record<Unit, PlateSet>): number {
  if (bar === 'none') return 0;
  return bar === 'barbell' ? plates[unit].bar : BAR_WEIGHTS[bar][unit];
}

/** The plate set for one exercise: its unit's plates, on its bar. */
export const plateSetFor = (bar: Bar, unit: Unit, plates: Record<Unit, PlateSet>): PlateSet => ({ bar: barWeight(bar, unit, plates), plates: plates[unit].plates });

// ---------- which bar ----------

const EZ = /\bez\b|\bez[- ]?bar\b|\bcurl bar\b/i;
const TRAP = /\b(trap|hex)[- ]?bar\b/i;
/** Done with something else, even when the name has "squat" or "press" in it. */
const NOT_A_BAR = /\bdumbbells?\b|\bdbs?\b|\bkettlebells?\b|\bkbs?\b|\bcable\b|\bmachine\b|\bsmith\b|\bbands?\b|\bgoblet\b|\blandmine\b|\bsled\b|\bleg press\b|\bhack squat\b|\bplate\b|\bbodyweight\b|\bpistol\b|\bjump\b|\bair squats?\b|\bsplit squats?\b|\bbulgarian\b|\bsissy\b|\bcossack\b|\bsingle[- ]leg\b|\bpull-?ups?\b/i;
const BARBELL = /\bbarbell\b|\bbb\b|\bsquats?\b|\bdeadlifts?\b|\bbench press\b/i;

/**
 * A guess at the bar from the name and the library: an exercise whose main equipment is a
 * barbell, or whose name says so (squat, deadlift, bench press). Not weight and reps: no bar.
 */
export function guessBar(name: string, metric: Metric): Bar {
  if (metric !== 'weight_reps' || !name.trim()) return 'none';
  if (EZ.test(name)) return 'ez';
  if (TRAP.test(name)) return 'trap';
  if (NOT_A_BAR.test(name)) return 'none';
  if (BARBELL.test(name)) return 'barbell';
  return findInLibrary(name, BUILT_IN)?.equipment[0] === 'barbell' ? 'barbell' : 'none';
}

interface BarExercise {
  name: string;
  metric: Metric;
  bar?: Bar;
  perSide?: PerSide;
}

/** The exercise's bar: what was chosen for it, or else the guess. */
export const barOf = (ex: BarExercise): Bar => (ex.metric !== 'weight_reps' ? 'none' : (ex.bar ?? guessBar(ex.name, ex.metric)));

/** Whether to show plates: a weight on a bar, and not a weight per side (one dumbbell of two). */
export const usesBar = (ex: BarExercise): boolean => barOf(ex) !== 'none' && !perSideOf(ex).weight;

// ---------- plates for a weight ----------

/** A weight that can be loaded, and its plates on each side, heaviest first. */
export interface Load {
  total: number;
  perSide: number[];
}

export type PlateResult =
  | { kind: 'exact'; perSide: number[] }
  /** Can't be loaded exactly: the nearest loads below and above (either may be missing). */
  | { kind: 'nearest'; below?: Load; above?: Load }
  /** Lighter than the empty bar. */
  | { kind: 'underBar'; bar: number };

const cents = (x: number): number => Math.round(x * 100);
const gcd = (a: number, b: number): number => (b === 0 ? a : gcd(b, a % b));

/**
 * The plates for `total` on `set`'s bar: the fewest plates, heaviest first when there's a tie.
 * When it can't be loaded, the nearest totals that can. A bar of 0 is plates alone.
 */
export function loadFor(total: number, set: PlateSet): PlateResult {
  const bar = cents(set.bar);
  const want = cents(Math.min(total, MAX_TOTAL));
  if (want < bar) return { kind: 'underBar', bar: set.bar };
  // Distinct sizes, heaviest first, in hundredths.
  const sizes = [...new Set(set.plates.map(cents).filter((p) => p > 0))].sort((a, b) => b - a);
  const barOnly: Load = { total: set.bar, perSide: [] };
  if (want === bar) return total > MAX_TOTAL ? { kind: 'nearest', below: barOnly } : { kind: 'exact', perSide: [] };
  if (sizes.length === 0) return { kind: 'nearest', below: barOnly };

  // Steps of one pair of the smallest common size: everything loadable is a whole number of them.
  const step = sizes.reduce(gcd);
  const pair = 2 * step;
  const target = (want - bar) / pair;
  const maxUnits = Math.ceil(target) + sizes[0]! / step;
  // fewest[i]: fewest plates a side to make i steps (Infinity: can't).
  const fewest = new Array<number>(maxUnits + 1).fill(Infinity);
  fewest[0] = 0;
  const units = sizes.map((p) => p / step);
  for (let i = 1; i <= maxUnits; i++) {
    for (const u of units) if (u <= i && fewest[i - u]! + 1 < fewest[i]!) fewest[i] = fewest[i - u]! + 1;
  }
  // Heaviest first among the fewest: take the heaviest plate that still leaves a fewest way.
  const platesFor = (i: number): number[] => {
    const out: number[] = [];
    while (i > 0) {
      const k = units.findIndex((u) => u <= i && fewest[i - u] === fewest[i]! - 1);
      out.push(sizes[k]! / 100);
      i -= units[k]!;
    }
    return out;
  };
  const loadAt = (i: number): Load => ({ total: (bar + i * pair) / 100, perSide: platesFor(i) });

  if (total <= MAX_TOTAL && Number.isInteger(target) && fewest[target]! < Infinity) return { kind: 'exact', perSide: platesFor(target) };
  let below: Load | undefined;
  for (let i = Math.min(Math.floor(target), maxUnits); i >= 0; i--) {
    if (fewest[i]! < Infinity) {
      below = loadAt(i);
      break;
    }
  }
  let above: Load | undefined;
  if (total <= MAX_TOTAL) {
    for (let i = Math.ceil(target); i <= maxUnits; i++) {
      if (fewest[i]! < Infinity && i > target) {
        above = loadAt(i);
        break;
      }
    }
  }
  return { kind: 'nearest', below, above };
}

/** A load's plates for one side as text, heaviest first: "45 · 25". */
export const platesText = (perSide: number[]): string => perSide.join(' · ');

// ---------- warm-ups ----------

/** One step of the warm-up ramp: a share of the work weight (0: the empty bar), for some reps. */
export interface WarmupStep {
  pct: number;
  reps: number;
}

/** The fixed ramp: the bar × 10, then 50% × 5, 70% × 3, 85% × 1. */
export const WARMUP_STEPS: WarmupStep[] = [
  { pct: 0, reps: 10 },
  { pct: 0.5, reps: 5 },
  { pct: 0.7, reps: 3 },
  { pct: 0.85, reps: 1 },
];

export interface WarmupSet {
  weight: number;
  reps: number;
  perSide: number[];
}

/**
 * Warm-up sets up to a work weight. Each step rounds down to a weight that can be loaded, never
 * below the bar; a step that lands on an earlier one, or on the work weight or above, is left
 * out. Work at or under the bar: no warm-up.
 */
export function warmupRamp(work: number, set: PlateSet, steps: WarmupStep[] = WARMUP_STEPS): WarmupSet[] {
  if (cents(work) <= cents(set.bar)) return [];
  const out: WarmupSet[] = [];
  for (const { pct, reps } of steps) {
    const r = loadFor(work * pct, set);
    const load: Load = r.kind === 'exact' ? { total: work * pct, perSide: r.perSide } : r.kind === 'nearest' && r.below ? r.below : { total: set.bar, perSide: [] };
    const weight = cents(load.total) / 100;
    if (cents(weight) >= cents(work) || out.some((w) => cents(w.weight) >= cents(weight))) continue;
    out.push({ weight, reps, perSide: load.perSide });
  }
  return out;
}
