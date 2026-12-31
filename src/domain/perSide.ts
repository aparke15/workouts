import { BUILT_IN, findInLibrary } from './library';
import type { Metric } from './types';

/*
 * Exercises done a side at a time, or with a weight in each hand, show "/ side" on what's per
 * side: the weight (a dumbbell in each hand), the reps or time (one arm or leg at a time), or
 * both (dumbbell lunges). An exercise keeps what was chosen for it; one that never had a
 * choice gets a guess from its name and the library's equipment, so existing programs and
 * the templates show it too.
 */

export interface PerSide {
  /** The weight is what's in each hand (two dumbbells), not the total. */
  weight?: boolean;
  /** The reps or time are for each side (one arm or leg at a time). */
  amount?: boolean;
}

/** One arm or leg at a time: reps or time are per side. A plain "dumbbell row" is the one-arm row braced on a bench. */
const UNILATERAL =
  /\b(single|one)[- ]?(arm|leg|hand|side)(ed)?\b|\bunilateral\b|\blunges?\b|\bsplit squats?\b|\bstep[- ]?ups?\b|\bside[- ]?planks?\b|\bpistol\b|\bbulgarian\b|\bcossack\b|\bcopenhagen\b|\bconcentration curl|\bside[- ]lying\b|^\s*dumbbell rows?\s*$/i;

/** Done with one dumbbell or kettlebell, so its weight is the weight, not one of two. */
const ONE_IMPLEMENT =
  /\b(single|one)[- ]?(arm|hand)\b|\bgoblet\b|\bpullovers?\b|\bswings?\b|\bwindmills?\b|\bturkish\b|\bsingle (dumbbell|kettlebell)\b|\bconcentration curl|\bsingle[- ]leg (romanian )?deadlifts?\b|\bhalos?\b|\bsit-?ups?\b|\bcrunch(es)?\b|\bside bends?\b|\bsvend\b|\bhip thrusts?\b|\bjefferson\b|\bsumo squats?\b|\bside[- ]lying\b|\bpistol\b|^\s*dumbbell rows?\s*$/i;

/** Two of them, one in each hand. */
const PAIR = /\bdumbbells?\b|\bdbs?\b|\bdouble kettlebells?\b|\bkettlebells\b/i;

export function guessPerSide(name: string, metric: Metric): PerSide {
  if (metric === 'interval' || !name.trim()) return {};
  const entry = findInLibrary(name, BUILT_IN);
  // The library only counts when dumbbells are its main way of doing it (not "barbell or dumbbell").
  const libraryDumbbells = entry?.equipment[0] === 'dumbbell' && !entry.equipment.includes('barbell') && !/\bkettlebell|\bbarbell|\bcable|\bmachine/i.test(name);
  const dumbbells = PAIR.test(name) || libraryDumbbells;
  const out: PerSide = {};
  if (metric === 'weight_reps' && dumbbells && !ONE_IMPLEMENT.test(name)) out.weight = true;
  // Jump lunges for time alternate legs: the time is the whole set.
  if (UNILATERAL.test(name) && !(metric === 'time' && /\b(jump|jumping|plyo)\b/i.test(name))) out.amount = true;
  return out;
}

/** What's per side for this exercise: what was chosen, or else the guess. */
export const perSideOf = (ex: { name: string; metric: Metric; perSide?: PerSide }): PerSide => (ex.metric === 'interval' ? {} : (ex.perSide ?? guessPerSide(ex.name, ex.metric)));

export const SIDE = ' / side';
