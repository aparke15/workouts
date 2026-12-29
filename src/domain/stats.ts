import { groupsOf, historyKey, mainMuscles, type LibraryEntry, type MuscleGroup } from './library';
import { countsAsWork, SET_TYPE_LABELS } from './setTypes';
import type { Day, Exercise, Metric, Program, SetLog, SetType, Unit, Workout } from './types';

/*
 * Progress across programs, built only from what's already logged. An exercise's history is
 * every logged set of every exercise with the same name (ignoring case and spacing, and counting
 * the library's aliases: see historyKey), in every program in this space, so "back squat" in
 * program 1 and "squat" in program 2 are one line on a chart.
 */

export interface StatsInput {
  programs: Program[];
  days: Day[];
  exercises: Exercise[];
  /** Live logs, one per planned set (see latestPerPlan). */
  logs: SetLog[];
  workouts: Workout[];
}

export const KG_PER_LB = 0.45359237;

/** Estimated one-rep max (Epley). A single is its own max; past 12 reps the estimate means little, so none. */
export function e1rm(weight: number, reps: number): number | undefined {
  if (!(weight > 0) || !(reps >= 1) || reps > 12) return undefined;
  return reps === 1 ? weight : weight * (1 + reps / 30);
}

export function convert(weight: number, from: Unit, to: Unit): number {
  if (from === to) return weight;
  return from === 'kg' ? weight / KG_PER_LB : weight * KG_PER_LB;
}

const round1 = (n: number) => Math.round(n * 10) / 10;

export interface LoggedSet {
  weight?: number;
  reps?: number;
  time?: number;
  /** Interval sets: AMRAP rounds (with `reps` as the extra reps), or EMOM rounds completed. */
  rounds?: number;
  /** Unset: a normal work set. Warm-ups are listed but count toward nothing (see domain/setTypes.ts). */
  type?: SetType;
}

/** One exercise on one day it was trained (one program week). */
export interface Session {
  date: number;
  programId: string;
  programName: string;
  week: number;
  sets: LoggedSet[];
  /** Heaviest set (ties: most reps). */
  top?: { weight: number; reps: number };
  best1rm?: number;
  mostReps?: number;
  longest?: number;
  /** Interval sets: most rounds (then extra reps). */
  mostRounds?: { rounds: number; reps: number };
  /** Weight × reps, summed. */
  volume: number;
}

export interface ExerciseHistory {
  key: string;
  /** Name, metric and unit as of the most recent use. Weights are shown in this unit. */
  name: string;
  metric: Metric;
  unit: Unit;
  /** Oldest first. */
  sessions: Session[];
}

export interface Records {
  heaviest?: { weight: number; reps: number; date: number };
  best1rm?: { value: number; date: number };
  mostReps?: { reps: number; date: number };
  longest?: { seconds: number; date: number };
  mostRounds?: { rounds: number; reps: number; date: number };
  volume?: { value: number; date: number };
}

const moreRounds = (a: { rounds: number; reps: number }, b: { rounds: number; reps: number } | undefined) => !b || a.rounds > b.rounds || (a.rounds === b.rounds && a.reps > b.reps);

function summarize(sets: LoggedSet[]): Pick<Session, 'top' | 'best1rm' | 'mostReps' | 'longest' | 'mostRounds' | 'volume'> {
  const out: Pick<Session, 'top' | 'best1rm' | 'mostReps' | 'longest' | 'mostRounds' | 'volume'> = { volume: 0 };
  for (const s of sets) {
    if (!countsAsWork(s.type)) continue;
    if (s.rounds !== undefined) {
      // Rounds (AMRAP's extra reps go with them, not toward "most reps").
      const score = { rounds: s.rounds, reps: s.reps ?? 0 };
      if (moreRounds(score, out.mostRounds)) out.mostRounds = score;
      if ((s.time ?? 0) > 0 && (out.longest === undefined || s.time! > out.longest)) out.longest = s.time;
      continue;
    }
    const w = s.weight ?? 0;
    const r = s.reps ?? 0;
    if (w > 0 && (!out.top || w > out.top.weight || (w === out.top.weight && r > out.top.reps))) out.top = { weight: w, reps: r };
    const est = e1rm(w, r);
    if (est !== undefined && (out.best1rm === undefined || est > out.best1rm)) out.best1rm = round1(est);
    if (r > 0 && (out.mostReps === undefined || r > out.mostReps)) out.mostReps = r;
    if ((s.time ?? 0) > 0 && (out.longest === undefined || s.time! > out.longest)) out.longest = s.time;
    out.volume += w * r;
  }
  out.volume = round1(out.volume);
  return out;
}

/** Every exercise's history in this space, keyed by `historyKey`. Templates don't count. */
export function buildHistories(input: StatsInput): Map<string, ExerciseHistory> {
  const programs = new Map(input.programs.filter((p) => !p.isTemplate && p.deletedAt === undefined).map((p) => [p.id, p]));
  const exercises = new Map(input.exercises.filter((e) => typeof e.name === 'string' && programs.has(e.programId)).map((e) => [e.id, e]));

  // Latest exercise record per name decides the label, metric and unit.
  const latest = new Map<string, Exercise>();
  for (const e of exercises.values()) {
    const k = historyKey(e.name, e.metric);
    const cur = latest.get(k);
    if (!cur || e.updatedAt > cur.updatedAt) latest.set(k, e);
  }

  const groups = new Map<string, { ex: Exercise; logs: SetLog[] }>();
  for (const l of input.logs) {
    if (l.deletedAt !== undefined || !l.done) continue;
    const ex = exercises.get(l.exerciseId);
    if (!ex) continue;
    const g = `${l.exerciseId}|${l.week}`;
    const cur = groups.get(g);
    if (cur) cur.logs.push(l);
    else groups.set(g, { ex, logs: [l] });
  }

  const out = new Map<string, ExerciseHistory>();
  for (const { ex, logs } of groups.values()) {
    const key = historyKey(ex.name, ex.metric);
    const head = latest.get(key)!;
    let h = out.get(key);
    if (!h) {
      h = { key, name: head.name.trim(), metric: head.metric, unit: head.progression.unit, sessions: [] };
      out.set(key, h);
    }
    const from = ex.progression.unit;
    const sets = logs
      .sort((a, b) => a.date - b.date)
      .map((l): LoggedSet => ({
        weight: l.actualWeight === undefined ? undefined : round1(convert(l.actualWeight, from, h.unit)),
        reps: l.actualReps,
        time: l.actualTime,
        rounds: l.actualRounds,
        ...(l.type && { type: l.type }),
      }));
    const program = programs.get(ex.programId)!;
    h.sessions.push({ date: logs[0]!.date, programId: program.id, programName: program.name, week: logs[0]!.week, sets, ...summarize(sets) });
  }
  for (const h of out.values()) h.sessions.sort((a, b) => a.date - b.date);
  return out;
}

export function recordsOf(h: Pick<ExerciseHistory, 'sessions'>): Records {
  const r: Records = {};
  for (const s of h.sessions) {
    if (s.top && (!r.heaviest || s.top.weight > r.heaviest.weight || (s.top.weight === r.heaviest.weight && s.top.reps > r.heaviest.reps))) r.heaviest = { ...s.top, date: s.date };
    if (s.best1rm !== undefined && (!r.best1rm || s.best1rm > r.best1rm.value)) r.best1rm = { value: s.best1rm, date: s.date };
    if (s.mostReps !== undefined && (!r.mostReps || s.mostReps > r.mostReps.reps)) r.mostReps = { reps: s.mostReps, date: s.date };
    if (s.longest !== undefined && (!r.longest || s.longest > r.longest.seconds)) r.longest = { seconds: s.longest, date: s.date };
    if (s.mostRounds && moreRounds(s.mostRounds, r.mostRounds)) r.mostRounds = { ...s.mostRounds, date: s.date };
    if (s.volume > 0 && (!r.volume || s.volume > r.volume.value)) r.volume = { value: s.volume, date: s.date };
  }
  return r;
}

export type NewRecord = 'heaviest' | 'best1rm' | 'mostReps' | 'longest' | 'mostRounds';

/**
 * Which records one new set beats, given the records before it. Nothing counts the first time
 * an exercise is ever logged: every set would be a "record". Metric decides what's tracked.
 * For a jump or throw, more reps isn't one, nor the 1RM estimated from them: they're done for quality.
 */
export function newRecords(metric: Metric, before: Records, set: LoggedSet, plyometric = false): NewRecord[] {
  const hadAny = before.heaviest || before.best1rm || before.mostReps || before.longest || before.mostRounds;
  if (!hadAny || !countsAsWork(set.type)) return [];
  const out: NewRecord[] = [];
  const w = set.weight ?? 0;
  const r = set.reps ?? 0;
  if (metric === 'weight_reps' && w > 0) {
    if (before.heaviest && w > before.heaviest.weight) out.push('heaviest');
    const est = e1rm(w, r);
    if (!plyometric && est !== undefined && before.best1rm && round1(est) > before.best1rm.value) out.push('best1rm');
  }
  if (metric === 'reps_only' && !plyometric && before.mostReps && r > before.mostReps.reps) out.push('mostReps');
  if (metric === 'time' && before.longest && (set.time ?? 0) > before.longest.seconds) out.push('longest');
  // Interval sets: more rounds (AMRAP, EMOM), or more reps in the lowest round (tabata).
  if (metric === 'interval' && set.rounds !== undefined && before.mostRounds && moreRounds({ rounds: set.rounds, reps: set.reps ?? 0 }, before.mostRounds)) out.push('mostRounds');
  if (metric === 'interval' && set.rounds === undefined && before.mostReps && r > before.mostReps.reps) out.push('mostReps');
  return out;
}

// ---------- weeks ----------

/** Local midnight on the Sunday that starts `t`'s week (as the calendar draws weeks). */
export function weekStart(t: number): number {
  const d = new Date(t);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() - d.getDay()).getTime();
}

const addWeeks = (start: number, n: number): number => {
  const d = new Date(start);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() + 7 * n).getTime();
};

export interface WeekSummary {
  start: number;
  workouts: number;
  sets: number;
  activeMs: number;
}

/** The last `count` weeks (oldest first, ending with this one): workouts finished, sets done, time trained. */
export function weeklySummary(input: Pick<StatsInput, 'logs' | 'workouts'>, count: number, now: number): WeekSummary[] {
  const thisWeek = weekStart(now);
  const weeks = Array.from({ length: count }, (_, i): WeekSummary => ({ start: addWeeks(thisWeek, i - count + 1), workouts: 0, sets: 0, activeMs: 0 }));
  const at = new Map(weeks.map((w) => [w.start, w]));
  for (const w of input.workouts) {
    if (w.deletedAt !== undefined) continue;
    const s = at.get(weekStart(w.endedAt));
    if (s) {
      s.workouts++;
      s.activeMs += w.activeMs;
    }
  }
  for (const l of input.logs) {
    if (l.deletedAt !== undefined || !l.done || !countsAsWork(l.type)) continue;
    const s = at.get(weekStart(l.date));
    if (s) s.sets++;
  }
  return weeks;
}

export interface MuscleWeek {
  /** Most sets first. Cardio and stretches aren't on the body, so they're left out. */
  muscles: { muscle: MuscleGroup; sets: number; exercises: string[] }[];
  /** Sets done this week, and the exercises they were for. */
  sets: number;
  exercises: number;
  /** Stretch sets done this week (known exercises, counted in `sets` and `exercises`, not toward any muscle). */
  stretches: number;
  /** Sets of exercises the library doesn't know the muscles of, so they count toward none. */
  unknown: { sets: number; names: string[] };
}

type ClassifiedExercise =
  | { kind: 'stretch' }
  | { kind: 'unknown' }
  | { kind: 'muscles'; credits: readonly [MuscleGroup, number][] };

/** Look up an exercise name once and resolve its muscle-group set credits (1 main, 0.5 helping; 0.5 for all of a jump's). */
function classifyExercise(name: string, find: (name: string) => LibraryEntry | undefined, cache: Map<string, ClassifiedExercise>): ClassifiedExercise {
  const cached = cache.get(name);
  if (cached) return cached;
  const entry = find(name);
  let res: ClassifiedExercise;
  if (entry?.stretch) {
    res = { kind: 'stretch' };
  } else if (!entry || entry.muscles.length === 0) {
    res = { kind: 'unknown' };
  } else {
    const full = new Set(mainMuscles(entry).flatMap(groupsOf));
    // A group once, however many of the entry's muscles stand for it ("shoulders" and "front delts").
    const credits = [...new Set(entry.muscles.flatMap(groupsOf))].map((m): [MuscleGroup, number] => [m, full.has(m) && !entry.plyometric ? 1 : 0.5]);
    res = { kind: 'muscles', credits };
  }
  cache.set(name, res);
  return res;
}

/**
 * Every live, done work set whose exercise has a name, classified once per exercise name through
 * the library. Shared by `muscleWeek` and `muscleLastTrained` so the two can never disagree on what counts.
 */
function* countedSets(
  input: Pick<StatsInput, 'logs' | 'exercises'>,
  find: (name: string) => LibraryEntry | undefined,
  keep?: (log: SetLog) => boolean,
): Generator<{ log: SetLog; ex: Exercise; name: string; entry: ClassifiedExercise }> {
  const exercises = new Map(input.exercises.map((e) => [e.id, e]));
  const cache = new Map<string, ClassifiedExercise>();
  for (const log of input.logs) {
    if (log.deletedAt !== undefined || !log.done || !countsAsWork(log.type)) continue;
    if (keep && !keep(log)) continue;
    const ex = exercises.get(log.exerciseId);
    if (!ex || typeof ex.name !== 'string') continue;
    const name = ex.name.trim().replace(/\s+/g, ' ');
    yield { log, ex, name, entry: classifyExercise(name, find, cache) };
  }
}

/**
 * Sets per muscle group in the week starting `start` (see weekStart). A set counts in full for
 * each of the exercise's main muscles and as half a set for each of the others it works. A jump or
 * throw is half a set for all of them.
 */
export function muscleWeek(input: Pick<StatsInput, 'logs' | 'exercises'>, find: (name: string) => LibraryEntry | undefined, start: number): MuscleWeek {
  const byMuscle = new Map<MuscleGroup, { sets: number; exercises: Set<string> }>();
  const names = new Set<string>();
  const unknown = new Set<string>();
  let sets = 0;
  let stretches = 0;
  let unknownSets = 0;
  for (const { ex, name, entry } of countedSets(input, find, (l) => weekStart(l.date) === start)) {
    sets++;
    names.add(historyKey(name, ex.metric));
    if (entry.kind === 'stretch') {
      stretches++;
      continue;
    }
    if (entry.kind === 'unknown') {
      unknownSets++;
      unknown.add(name);
      continue;
    }
    for (const [m, credit] of entry.credits) {
      const cur = byMuscle.get(m) ?? { sets: 0, exercises: new Set<string>() };
      cur.sets += credit;
      cur.exercises.add(name);
      byMuscle.set(m, cur);
    }
  }
  return {
    muscles: [...byMuscle]
      .map(([muscle, v]) => ({ muscle, sets: v.sets, exercises: [...v.exercises] }))
      .sort((a, b) => b.sets - a.sets || a.muscle.localeCompare(b.muscle)),
    sets,
    exercises: names.size,
    stretches,
    unknown: { sets: unknownSets, names: [...unknown] },
  };
}

/**
 * Timestamp of the latest counted set for each muscle group across all of the space's logs.
 * Shares `muscleWeek`'s counting rule (done, not deleted, not a warm-up, not a stretch, known to
 * the library, including helping muscles that get half a set). Never-trained muscles are absent.
 */
export function muscleLastTrained(input: Pick<StatsInput, 'logs' | 'exercises'>, find: (name: string) => LibraryEntry | undefined): Map<MuscleGroup, number> {
  const last = new Map<MuscleGroup, number>();
  for (const { log, entry } of countedSets(input, find)) {
    if (entry.kind !== 'muscles') continue;
    for (const [m] of entry.credits) {
      const prev = last.get(m);
      if (prev === undefined || log.date > prev) last.set(m, log.date);
    }
  }
  return last;
}

/**
 * Weeks in a row with at least one finished workout, counting back from this week. This week
 * not having one yet doesn't break the streak: it isn't over.
 */
export function weekStreak(workouts: Workout[], now: number): number {
  const weeks = new Set(workouts.filter((w) => w.deletedAt === undefined).map((w) => weekStart(w.endedAt)));
  let start = weekStart(now);
  if (!weeks.has(start)) start = addWeeks(start, -1);
  let n = 0;
  while (weeks.has(start)) {
    n++;
    start = addWeeks(start, -1);
  }
  return n;
}

// ---------- export ----------

/** A CSV cell. Text that a spreadsheet would run as a formula (=, +, -, @, tab, CR) is quoted with a leading '. */
export function csvCell(v: string | number | undefined): string {
  if (v === undefined) return '';
  let s = String(v);
  if (typeof v === 'string' && /^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return /[",\n\r]/.test(s) || s !== s.trim() ? `"${s.replace(/"/g, '""')}"` : s;
}

const pad = (n: number) => String(n).padStart(2, '0');
const isoDate = (t: number) => {
  const d = new Date(t);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
};
const isoTime = (t: number) => {
  const d = new Date(t);
  return `${pad(d.getHours())}:${pad(d.getMinutes())}`;
};

/** Every logged set (skips included), oldest first, one row each. Weights in the unit they were logged in. New columns go at the end, so sheets keep theirs. */
export function setsCsv(input: StatsInput): string {
  const programs = new Map(input.programs.filter((p) => !p.isTemplate && p.deletedAt === undefined).map((p) => [p.id, p]));
  const days = new Map(input.days.map((d) => [d.id, d]));
  const exercises = new Map(input.exercises.map((e) => [e.id, e]));
  const header = ['date', 'time', 'program', 'week', 'day', 'exercise', 'weight', 'unit', 'reps', 'seconds', 'rounds', 'skipped', 'note', 'type'];
  const rows = input.logs
    .filter((l) => l.deletedAt === undefined && programs.has(l.programId) && typeof exercises.get(l.exerciseId)?.name === 'string')
    .sort((a, b) => a.date - b.date)
    .map((l) => {
      const ex = exercises.get(l.exerciseId)!;
      return [
        isoDate(l.date),
        isoTime(l.date),
        programs.get(l.programId)!.name,
        l.week,
        days.get(ex.dayId)?.name,
        ex.name,
        l.done ? l.actualWeight : undefined,
        l.done && l.actualWeight !== undefined ? ex.progression.unit : undefined,
        l.done ? l.actualReps : undefined,
        l.done ? l.actualTime : undefined,
        l.done ? l.actualRounds : undefined,
        l.done ? undefined : 'yes',
        l.note,
        l.done && l.type ? SET_TYPE_LABELS[l.type] : undefined,
      ];
    });
  return [header, ...rows].map((r) => r.map(csvCell).join(',')).join('\r\n') + '\r\n';
}
