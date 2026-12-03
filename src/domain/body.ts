import { convert } from './stats';
import type { BodyEntry, Unit } from './types';

/*
 * Body weight over time. Daily weight jumps around (water, food, time of day), so the trend is a
 * 7-day average: each day's value is the mean of the weigh-ins in the 7 days ending that day.
 */

export interface BodyPoint {
  date: string;
  /** Epoch ms at local midnight. */
  at: number;
  weight?: number;
  /** Mean of weigh-ins in the 7 days ending this one. */
  average?: number;
  bodyFat?: number;
}

const DAY = 86400_000;
export const atOf = (date: string): number => {
  const [y = 0, m = 1, d = 1] = date.split('-').map(Number);
  return new Date(y, m - 1, d).getTime();
};
const round1 = (n: number) => Math.round(n * 10) / 10;

/** Entries (any order, any unit) as points in `unit`, oldest first, with the 7-day average. */
export function bodyTrend(entries: BodyEntry[], unit: Unit): BodyPoint[] {
  const sorted = entries.filter((e) => e.deletedAt === undefined).sort((a, b) => a.date.localeCompare(b.date));
  const weighed = sorted.filter((e) => e.weight !== undefined).map((e) => ({ at: atOf(e.date), w: convert(e.weight!, e.unit, unit) }));
  return sorted.map((e) => {
    const at = atOf(e.date);
    // A week is 7 calendar days, whatever daylight saving does to the hours in between.
    const window = weighed.filter((x) => x.at <= at && x.at > at - 7 * DAY + DAY / 2);
    return {
      date: e.date,
      at,
      weight: e.weight === undefined ? undefined : round1(convert(e.weight, e.unit, unit)),
      average: e.weight === undefined || !window.length ? undefined : round1(window.reduce((s, x) => s + x.w, 0) / window.length),
      bodyFat: e.bodyFat,
    };
  });
}

/** Change in the 7-day average over the last `days` days (latest minus the one `days` before), if both exist. */
export function trendChange(points: BodyPoint[], days: number): number | undefined {
  const withAvg = points.filter((p) => p.average !== undefined);
  const last = withAvg[withAvg.length - 1];
  if (!last) return undefined;
  const before = [...withAvg].reverse().find((p) => p.at <= last.at - days * DAY + DAY / 2);
  return before ? round1(last.average! - before.average!) : undefined;
}
