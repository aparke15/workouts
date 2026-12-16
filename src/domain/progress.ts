import type { Day, Exercise, ID, SetLog, SetPlan } from './types';

export interface ProgramSnapshot {
  weeks: number;
  days: Day[];
  exercises: Exercise[];
  plans: SetPlan[];
  logs: SetLog[];
}

export function plansFor(s: ProgramSnapshot, dayId: ID, week: number): SetPlan[] {
  const exIds = new Set(s.exercises.filter((e) => e.dayId === dayId).map((e) => e.id));
  return s.plans.filter((p) => p.week === week && exIds.has(p.exerciseId));
}

/** A day's exercises that have sets planned that week, in order. */
export function sortedExercisesFor(s: ProgramSnapshot, dayId: ID, week: number): Exercise[] {
  const withPlans = new Set(plansFor(s, dayId, week).map((p) => p.exerciseId));
  return s.exercises.filter((e) => e.dayId === dayId && withPlans.has(e.id)).sort((a, b) => a.order - b.order);
}

/** A day is complete when every planned set that week has a log (done or skipped). Empty days count as complete. */
export function isDayComplete(s: ProgramSnapshot, dayId: ID, week: number): boolean {
  const logged = new Set(s.logs.map((l) => l.setPlanId));
  return plansFor(s, dayId, week).every((p) => logged.has(p.id));
}

export function dayHasWork(s: ProgramSnapshot, dayId: ID, week: number): boolean {
  return plansFor(s, dayId, week).length > 0;
}

/** Whether any set of the day was done that week, including one removed since. */
export function dayHasDoneSets(s: ProgramSnapshot, dayId: ID, week: number): boolean {
  const exIds = new Set(s.exercises.filter((e) => e.dayId === dayId).map((e) => e.id));
  return s.logs.some((l) => l.done && l.week === week && exIds.has(l.exerciseId));
}

/** A day is skipped when it's complete without a single set done. */
export function isDaySkipped(s: ProgramSnapshot, dayId: ID, week: number): boolean {
  return dayHasWork(s, dayId, week) && isDayComplete(s, dayId, week) && !dayHasDoneSets(s, dayId, week);
}

/**
 * Whether a week's skipped sets can be opened again: only until a later week has logs. Opening one
 * makes its week the current one, and weeks after the current one aren't frozen: regenerating
 * could add sets to weeks already finished.
 */
export function canUnskip(s: ProgramSnapshot, week: number): boolean {
  return !s.logs.some((l) => l.week > week);
}

/**
 * First week that still has an unfinished day (or no planned sets at all yet);
 * the last week once everything is done.
 */
export function currentWeek(s: ProgramSnapshot): number {
  const weeksWithPlans = new Set(s.plans.map((p) => p.week));
  for (let w = 1; w <= s.weeks; w++) {
    if (!weeksWithPlans.has(w)) return w;
    if (s.days.some((d) => !isDayComplete(s, d.id, w))) return w;
  }
  return Math.max(1, s.weeks);
}

/** Next day (by order) in `week` with work left to do, or null if the week is done. */
export function nextDay(s: ProgramSnapshot, week: number): Day | null {
  const ordered = [...s.days].sort((a, b) => a.order - b.order);
  return ordered.find((d) => dayHasWork(s, d.id, week) && !isDayComplete(s, d.id, week)) ?? null;
}

/** Weeks of one exercise whose plans are frozen: before the current week, or already logged. */
export function frozenWeeksFor(exerciseId: ID, logs: SetLog[], current: number): Set<number> {
  const frozen = new Set<number>();
  for (let w = 1; w < current; w++) frozen.add(w);
  for (const l of logs) if (l.exerciseId === exerciseId) frozen.add(l.week);
  return frozen;
}
