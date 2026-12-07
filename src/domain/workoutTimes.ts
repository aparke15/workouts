import type { Workout } from './types';

/*
 * Fixing a finished workout's times (say "end workout" was pressed the next morning). Pure; the
 * edit screen shows these and db/workout.ts saves them.
 */

export type WorkoutTimes = Pick<Workout, 'startedAt' | 'endedAt' | 'activeMs'>;

/** The longest a workout's time can be (see the workouts kind in kinds.ts). */
export const MAX_ACTIVE_MS = 7 * 86400_000;

/**
 * New times from an edit. Moving the start or end resets the time spent working out to the
 * whole span (pauses no longer known), unless the edit sets that too.
 */
export function retime(w: WorkoutTimes, change: Partial<WorkoutTimes>): WorkoutTimes {
  const startedAt = change.startedAt ?? w.startedAt;
  const endedAt = change.endedAt ?? w.endedAt;
  const moved = startedAt !== w.startedAt || endedAt !== w.endedAt;
  const activeMs = change.activeMs ?? (moved ? Math.max(0, endedAt - startedAt) : w.activeMs);
  return { startedAt, endedAt, activeMs };
}

/** What's wrong with these times, if anything. */
export function timesProblem(t: WorkoutTimes, at: number): string | undefined {
  if (![t.startedAt, t.endedAt, t.activeMs].every(Number.isFinite)) return 'enter a start, an end and a time';
  if (t.endedAt < t.startedAt) return 'it has to end after it starts';
  if (t.endedAt > at) return "it can't end in the future";
  if (t.activeMs < 0) return "the time can't be negative";
  if (t.activeMs > t.endedAt - t.startedAt) return 'the time is longer than from start to end';
  if (t.activeMs > MAX_ACTIVE_MS) return 'a workout can be at most a week long';
  return undefined;
}

const pad = (n: number) => String(n).padStart(2, '0');

/** A time as a datetime-local input's value (local time, to the minute). */
export function toLocalInput(t: number): string {
  const d = new Date(t);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** A datetime-local input's value as a time; NaN if it isn't one. */
export function fromLocalInput(s: string): number {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(s);
  if (!m) return NaN;
  const [, y, mo, d, h, mi] = m.map(Number) as [number, number, number, number, number, number];
  return new Date(y, mo - 1, d, h, mi).getTime();
}
