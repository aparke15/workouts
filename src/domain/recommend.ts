import { fmtNum } from './numbers';
import type { RepRange } from './repRange';
import { round } from './goals';
import { judgedAgainstGoal } from './setTypes';
import type { SetType } from './types';

/** Exercise names match across programs ignoring case, spaces and punctuation ("Lat Pull Down" = "lat pulldown"). */
export const normalizeName = (name: string): string => name.toLowerCase().replace(/[^a-z0-9]/g, '');

export interface LoggedSet {
  week: number;
  weight?: number;
  reps?: number;
  done: boolean;
  /** Warm-ups and drop sets aren't judged against the range, so they're left out. */
  type?: SetType;
}

export interface Recommendation {
  weight?: number;
  /** Plain-language why, shown next to the number. */
  reason: string;
  /** e.g. "wk 6: 45×12, 45×8, 45×8" */
  lastWeek?: string;
  kind: 'bump' | 'repeat' | 'back_off' | 'none';
}

/** Whether a set says anything about a start weight: done, judged against its goal, with a weight and reps. */
export const countsForStart = (s: LoggedSet): boolean => s.done && judgedAgainstGoal(s.type) && s.weight !== undefined && s.weight > 0 && s.reps !== undefined;

/** The sets a start weight is worked out from: the last week that has any that count. */
export function lastWeekSets<T extends LoggedSet>(sets: T[]): T[] {
  const usable = sets.filter(countsForStart);
  const week = Math.max(...usable.map((s) => s.week));
  return usable.filter((s) => s.week === week);
}

/** Most common weight among sets (ties → heavier). */
export function workingWeight(sets: LoggedSet[]): number | undefined {
  const counts = new Map<number, number>();
  for (const s of sets) if (s.weight !== undefined && s.weight > 0) counts.set(s.weight, (counts.get(s.weight) ?? 0) + 1);
  return [...counts.entries()].sort((a, b) => b[1] - a[1] || b[0] - a[0])[0]?.[0];
}

/**
 * Start weight for the next program, using the same rule as double progression on the
 * last week that has weighted sets:
 *  - the working weight is the most common weight that week (ties → heavier)
 *  - every set at it reached the top of the range → working weight + increment
 *  - at least half reached the bottom of the range → repeat it
 *  - otherwise → step back one increment
 */
export function recommendStartWeight(sets: LoggedSet[], range: RepRange | null, increment: number): Recommendation {
  const last = lastWeekSets(sets);
  if (last.length === 0 || !range) return { kind: 'none', reason: 'no weighted sets logged' };
  const working = workingWeight(last)!;
  const atWorking = last.filter((s) => s.weight === working);
  const lastWeek = `wk ${last[0]!.week}: ${last.map((s) => `${fmtNum(s.weight!)}×${s.reps}`).join(', ')}`;
  const w = fmtNum(working);

  if (atWorking.every((s) => s.reps! >= range.max)) {
    return { kind: 'bump', weight: round(working + increment), reason: `hit ${range.max} on every set at ${w}, so add ${fmtNum(increment)}`, lastWeek };
  }
  const inRange = atWorking.filter((s) => s.reps! >= range.min).length;
  if (inRange * 2 >= atWorking.length) {
    return { kind: 'repeat', weight: working, reason: `in range at ${w} but not ${range.max} on every set, so repeat`, lastWeek };
  }
  return { kind: 'back_off', weight: Math.max(0, round(working - increment)), reason: `mostly under ${range.min} reps at ${w}, so step back`, lastWeek };
}
