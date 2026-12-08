import type { CheckIn, Rating } from './types';

/*
 * Weekly check-ins: how the week felt (sleep, soreness, energy, 1 to 5) and a line of text. A
 * check-in is the client's own (an account record); a trainer sees it only if the client shares
 * check-ins with them. Weeks run Sunday to Saturday, local time, like the clients overview.
 */

export type CheckInField = 'sleep' | 'soreness' | 'energy';

/** The three ratings, in the sheet's order, with the words at each end of the scale. */
export const CHECK_IN_FIELDS: readonly { key: CheckInField; low: string; high: string }[] = [
  { key: 'sleep', low: 'poor', high: 'great' },
  { key: 'soreness', low: 'none', high: 'very sore' },
  { key: 'energy', low: 'low', high: 'high' },
];

export const RATINGS: readonly Rating[] = [1, 2, 3, 4, 5];

const pad = (n: number) => String(n).padStart(2, '0');

/** The local Sunday starting t's week, as YYYY-MM-DD. */
export function weekStartKey(t: number): string {
  const d = new Date(t);
  const s = new Date(d.getFullYear(), d.getMonth(), d.getDate() - d.getDay());
  return `${s.getFullYear()}-${pad(s.getMonth() + 1)}-${pad(s.getDate())}`;
}

/** The week before (by calendar date, so daylight saving doesn't shift it). */
export function previousWeekKey(weekStart: string): string {
  const [y = 0, m = 1, d = 1] = weekStart.split('-').map(Number);
  return weekStartKey(new Date(y, m - 1, d - 7, 12).getTime());
}

export interface CheckInValues {
  sleep?: Rating;
  soreness?: Rating;
  energy?: Rating;
  text?: string;
}

/** Whether there's anything to keep: a rating, or some text. */
export const hasAnything = (v: CheckInValues): boolean => v.sleep !== undefined || v.soreness !== undefined || v.energy !== undefined || (v.text ?? '').trim() !== '';

/** This week's check-in, else last week's (marked so), else none. Deleted ones don't count. */
export function latestCheckIn(checkIns: readonly CheckIn[], now: number): { c: CheckIn; thisWeek: boolean } | undefined {
  const live = checkIns.filter((c) => c.deletedAt === undefined && hasAnything(c));
  const thisWeek = weekStartKey(now);
  const mine = live.find((c) => c.weekStart === thisWeek);
  if (mine) return { c: mine, thisWeek: true };
  const last = live.find((c) => c.weekStart === previousWeekKey(thisWeek));
  return last ? { c: last, thisWeek: false } : undefined;
}

/** "sleep 4 · soreness 2 · energy 3": the ratings given, in order. */
export const ratingsLine = (c: CheckInValues): string =>
  CHECK_IN_FIELDS.filter((f) => c[f.key] !== undefined)
    .map((f) => `${f.key} ${c[f.key]}`)
    .join(' · ');
