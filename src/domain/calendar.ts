import { isCopiedId, originOf } from './ids';
import { isOneOffs } from './oneOff';
import { countsAsWork } from './setTypes';
import { countedOnce, liveTraining } from './training';
import type { Day, Exercise, Program, SetLog, Workout } from './types';

/*
 * What the calendar marks: a day's training, worked out from what's logged. Pure; the calendar
 * screen reads the records and draws it.
 */

/** A local calendar day, as y-m-d (months and days not padded). */
export const dayKey = (t: number | Date): string => {
  const d = new Date(t);
  return `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()}`;
};

export const fromKey = (k: string): Date => {
  const [y = 0, m = 1, d = 1] = k.split('-').map(Number);
  return new Date(y, m - 1, d);
};

export interface TrainingInput {
  workouts: Workout[];
  days: Pick<Day, 'id' | 'name'>[];
  /** Every program, deleted ones included: their training is left out (see liveTraining). */
  programs: Pick<Program, 'id' | 'name' | 'deletedAt'>[];
  exercises: Pick<Exercise, 'id' | 'dayId'>[];
  logs: SetLog[];
}

/** A day's training: a finished workout, or sets logged without starting one. */
export interface Done {
  id: string;
  /** The program and day trained (a one-off's are the hidden program's). */
  programId: string;
  dayId: string;
  dayName: string;
  programName: string;
  week: number;
  /** A finished workout's time. */
  activeMs?: number;
  /** A finished workout's id (to edit it). */
  workoutId?: string;
  /** Training outside any program (see domain/oneOff.ts). */
  oneOff?: boolean;
  /** Sets logged outside a workout. */
  sets?: number;
}

/**
 * Finished workouts in this space, by local calendar day. Sets logged without starting a workout
 * (or in one that's still going on someone's phone) count too, once per program day and week,
 * so a client who logs that way still shows up on their trainer's calendar. Training kept both in a
 * program and in a device copy of it shows once.
 */
export function trainingByDay(input: TrainingInput): Map<string, Done[]> {
  const { days, programs, exercises } = input;
  const training = liveTraining(programs, input.workouts, input.logs);
  const workouts = countedOnce(training.workouts);
  const logs = countedOnce(training.logs);
  const dayNames = new Map(days.map((d) => [d.id, d.name]));
  const programNames = new Map(programs.map((p) => [p.id, p.name]));
  const dayOf = new Map(exercises.map((e) => [e.id, e.dayId]));
  const out = new Map<string, Done[]>();
  const add = (k: string, d: Done) => out.set(k, [...(out.get(k) ?? []), d]);
  const finished = [...workouts].sort((a, b) => a.endedAt - b.endedAt);
  const covered = new Set(training.workouts.map((w) => `${w.programId}|${w.dayId}|${w.week}`));
  // The same day of training, finished on one side of a device copy and only logged on the other.
  const twin = (t: number, x: { programId: string; week: number }, dayId: string, copied: boolean) => `${copied}|${dayKey(t)}|${originOf(x.programId)}|${originOf(dayId)}|${x.week}`;
  const twins = new Set(finished.map((w) => twin(w.endedAt, w, w.dayId, isCopiedId(w.id))));
  for (const w of finished) {
    add(dayKey(w.endedAt), {
      id: w.id,
      programId: w.programId,
      dayId: w.dayId,
      workoutId: w.id,
      dayName: dayNames.get(w.dayId) ?? 'workout',
      programName: programNames.get(w.programId) ?? '',
      week: w.week,
      activeMs: w.activeMs,
      ...(isOneOffs(w.programId) ? { oneOff: true } : {}),
    });
  }
  // The rest: done work sets (each planned set once, however often it was re-logged) with no finished workout for their program day and week.
  const loose = new Map<string, { k: string; dayId: string; programId: string; week: number; plans: Set<string>; at: number }>();
  for (const l of logs) {
    // A warm-up isn't training: a day with only warm-ups logged isn't a training day.
    if (!l.done || !countsAsWork(l.type)) continue;
    const dayId = dayOf.get(l.exerciseId);
    if (!dayId || covered.has(`${l.programId}|${dayId}|${l.week}`) || twins.has(twin(l.date, l, dayId, !isCopiedId(l.id)))) continue;
    const k = dayKey(l.date);
    const g = `${k}|${l.programId}|${dayId}|${l.week}`;
    const cur = loose.get(g);
    if (cur) {
      cur.plans.add(l.setPlanId);
      cur.at = Math.min(cur.at, l.date);
    } else loose.set(g, { k, dayId, programId: l.programId, week: l.week, plans: new Set([l.setPlanId]), at: l.date });
  }
  for (const [g, x] of [...loose].sort(([, a], [, b]) => a.at - b.at)) {
    add(x.k, { id: g, programId: x.programId, dayId: x.dayId, dayName: dayNames.get(x.dayId) ?? 'workout', programName: programNames.get(x.programId) ?? '', week: x.week, sets: x.plans.size, ...(isOneOffs(x.programId) ? { oneOff: true } : {}) });
  }
  return out;
}
