import type { Actuals, Exercise, GoalValues, ID, Metric, SetLog, SetPlan, SetType } from './types';
import { round } from './numbers';
import { dropWeight, judgedAgainstGoal, typeOf } from './setTypes';
import { emomRounds, resultKind, timerSeconds } from './intervals';
import { parseRepRange, type RepRange } from './repRange';

export { round };

export function effectiveGoal(plan: SetPlan): GoalValues {
  return {
    weight: plan.override?.weight ?? plan.goalWeight,
    reps: plan.override?.reps ?? plan.goalReps,
    time: plan.override?.time ?? plan.goalTime,
  };
}

export function isOverridden(plan: SetPlan): boolean {
  const o = plan.override;
  return o !== undefined && (o.weight !== undefined || o.reps !== undefined || o.time !== undefined);
}

/** Did a log meet its goal? Used for green (hit) / amber (missed). */
/** The parts of a log that say how a set went. */
export type LoggedValues = Pick<SetLog, 'done' | 'actualWeight' | 'actualReps' | 'actualTime'>;

export function hitGoal(metric: Metric, goal: GoalValues, log: LoggedValues): boolean {
  if (!log.done) return false;
  switch (metric) {
    case 'weight_reps':
      return (goal.weight === undefined || (log.actualWeight ?? 0) >= goal.weight) && (log.actualReps ?? 0) >= (goal.reps ?? 0);
    case 'reps_only':
      return (log.actualReps ?? 0) >= (goal.reps ?? 0);
    case 'time':
      return (log.actualTime ?? 0) >= (goal.time ?? 0);
    case 'interval':
      // The goal is to get through the timer; how it went is in the log (rounds, reps, time).
      return true;
  }
}

export type SetStatus = 'open' | 'hit' | 'miss' | 'skip' | 'logged';

/** How a set shows: hit (green) or missed (amber); a warm-up or drop set isn't judged, so it's only logged. */
export function setStatus(metric: Metric, goal: GoalValues, log: (LoggedValues & Pick<SetLog, 'type'>) | undefined): SetStatus {
  if (!log) return 'open';
  if (!log.done) return 'skip';
  if (!judgedAgainstGoal(log.type)) return 'logged';
  return hitGoal(metric, goal, log) ? 'hit' : 'miss';
}

// ---------- the set form ----------

/** The set form's values: everything a set can log but its type, which the form keeps apart. */
export type SetValues = Required<Omit<Actuals, 'type'>>;

/**
 * What the set form starts at: the plan's goal, with the last weight lifted when it has none. An
 * interval set starts out as the whole timer done: every EMOM round, the timer's full time. A
 * drop set starts at 80% of `previous` (the set before it: as logged, else its goal weight).
 */
export function goalValues(ex: Exercise, plan: SetPlan, lastWeight: number | undefined, opts: { type?: SetType; previous?: number } = {}): SetValues {
  const goal = effectiveGoal(plan);
  const weight = opts.type === 'drop' && opts.previous !== undefined ? dropWeight(opts.previous, ex) : (goal.weight ?? lastWeight ?? 0);
  const base = { weight, reps: goal.reps ?? 0, time: goal.time ?? 0, rounds: 0 };
  if (ex.metric !== 'interval' || !ex.timer) return base;
  return { ...base, rounds: resultKind(ex.timer) === 'emom' ? emomRounds(ex.timer) : 0, time: timerSeconds(ex.timer) };
}

/** Whether the form's values `v` are still its goal, for what the exercise logs. An interval set always is. */
export function matchesGoal(metric: Metric, v: SetValues, goal: SetValues): boolean {
  switch (metric) {
    case 'weight_reps':
      return v.weight === goal.weight && v.reps === goal.reps;
    case 'reps_only':
      return v.reps === goal.reps;
    case 'time':
      return v.time === goal.time;
    case 'interval':
      return true;
  }
}

/** What a set of `ex` logs from the form's values: what its metric (and an interval set, its timer) records. */
export function actualsFor(ex: Exercise, v: SetValues): Actuals {
  switch (ex.metric) {
    case 'weight_reps':
      return { weight: v.weight, reps: v.reps };
    case 'reps_only':
      return { reps: v.reps };
    case 'time':
      return { time: v.time };
    case 'interval':
      switch (ex.timer ? resultKind(ex.timer) : 'time') {
        case 'amrap':
          return { rounds: v.rounds, reps: v.reps };
        case 'emom':
          return { rounds: v.rounds };
        case 'tabata':
          return { reps: v.reps };
        case 'time':
          return { time: v.time };
      }
  }
}

export type GoalResult = 'above' | 'at' | 'below' | 'skipped';

/** How a logged set compared with its goal: met it exactly, beat it, fell short, or skipped. */
export function goalResult(metric: Metric, goal: GoalValues, log: LoggedValues): GoalResult {
  if (!log.done) return 'skipped';
  if (!hitGoal(metric, goal, log)) return 'below';
  const over =
    metric === 'weight_reps'
      ? (goal.weight !== undefined && (log.actualWeight ?? 0) > goal.weight) || (log.actualReps ?? 0) > (goal.reps ?? 0)
      : metric === 'reps_only'
        ? (log.actualReps ?? 0) > (goal.reps ?? 0)
        : metric === 'time'
          ? (log.actualTime ?? 0) > (goal.time ?? 0)
          : false;
  return over ? 'above' : 'at';
}

export function setCountForWeek(ex: Exercise, week: number): number {
  return ex.weekSetCounts[week] ?? ex.defaultSets;
}

export function lastActiveWeek(ex: Exercise, programWeeks: number): number {
  return Math.min(ex.activeUntilWeek ?? programWeeks, programWeeks);
}

export function isExerciseInWeek(ex: Exercise, week: number, programWeeks: number): boolean {
  return week >= ex.activeFromWeek && week <= lastActiveWeek(ex, programWeeks);
}

export interface GenerateInput {
  exercise: Exercise;
  programWeeks: number;
  /** Active (not deleted) plans of this exercise. */
  plans: SetPlan[];
  /** Active logs of this exercise. */
  logs: SetLog[];
  /** Weeks whose goals must not change (past weeks, or weeks with logs). */
  frozenWeeks: ReadonlySet<number>;
  /**
   * Weeks before this are fully frozen. Frozen weeks at or after it (logged this/future week)
   * keep their goals but still follow set-count changes, so a set can be added mid-workout.
   */
  currentWeek: number;
}

export interface PlanDraft {
  week: number;
  setNumber: number;
  goalWeight?: number;
  goalReps?: number;
  goalTime?: number;
}

export interface GeneratedGoals {
  goalWeight?: number;
  goalReps?: number;
  goalTime?: number;
}

export interface GenerateResult {
  create: PlanDraft[];
  update: { id: ID; goals: GeneratedGoals }[];
  remove: ID[];
}

/** What a set number carries into the next week. reps/time undefined = top of the rep range. */
interface Chain {
  weight?: number;
  reps?: number;
  time?: number;
}

function chainFor(prev: Map<number, Chain>, setNumber: number, initial: Chain): Chain {
  const exact = prev.get(setNumber);
  if (exact) return exact;
  // A set that didn't exist last week inherits from the nearest lower set, else the first one.
  const keys = [...prev.keys()].sort((a, b) => a - b);
  const lower = keys.filter((k) => k < setNumber).pop();
  const k = lower ?? keys[0];
  return (k !== undefined ? prev.get(k) : undefined) ?? initial;
}

function nextChain(plan: SetPlan, carried: Chain): Chain {
  const o = plan.override?.propagate ? plan.override : undefined;
  return {
    weight: o?.weight ?? plan.goalWeight,
    reps: o?.reps ?? carried.reps,
    time: o?.time ?? carried.time,
  };
}

/**
 * Double progression: every set of the week that's judged against its goal was logged as done and
 * hit the top of the rep range. Warm-ups and drop sets are left out: as logged, or as planned when
 * skipped or not logged (see domain/setTypes.ts). With none left, there's no bump.
 */
export function weekEarnedBump(plans: SetPlan[], logs: SetLog[], range: RepRange, ex: Pick<Exercise, 'id' | 'metric' | 'lastSet'>): boolean {
  const byPlan = new Map(logs.map((l) => [l.setPlanId, l]));
  const judged = plans.filter((p) => judgedAgainstGoal(typeOf(ex, p, plans, byPlan.get(p.id))));
  if (judged.length === 0) return false;
  return judged.every((p) => {
    const log = byPlan.get(p.id);
    return log !== undefined && log.done && (log.actualReps ?? 0) >= range.max;
  });
}

function goalsFor(metric: Metric, chain: Chain, range: RepRange | null): GeneratedGoals {
  const top = range?.max;
  switch (metric) {
    case 'weight_reps':
      return { goalWeight: chain.weight, goalReps: chain.reps ?? top };
    case 'reps_only':
      return { goalReps: chain.reps ?? top };
    case 'time':
      return { goalTime: chain.time ?? top };
    case 'interval':
      return {};
  }
}

const sameGoals = (p: SetPlan, g: GeneratedGoals) =>
  p.goalWeight === g.goalWeight && p.goalReps === g.goalReps && p.goalTime === g.goalTime;

/**
 * Computes the set plans an exercise should have across the program, and diffs against what exists.
 * Frozen weeks are never touched; overrides are never touched (only the generated values under them).
 */
export function generatePlans(input: GenerateInput): GenerateResult {
  const { exercise: ex, programWeeks, plans, logs, frozenWeeks, currentWeek } = input;
  const loggedPlans = new Set(logs.map((l) => l.setPlanId));
  const range = parseRepRange(ex.repRange);
  const from = ex.activeFromWeek;
  const until = lastActiveWeek(ex, programWeeks);
  const result: GenerateResult = { create: [], update: [], remove: [] };

  const byWeek = new Map<number, Map<number, SetPlan>>();
  for (const p of plans) {
    let m = byWeek.get(p.week);
    if (!m) byWeek.set(p.week, (m = new Map()));
    const dupe = m.get(p.setNumber);
    if (dupe && !frozenWeeks.has(p.week)) result.remove.push(p.id);
    else m.set(p.setNumber, p);
  }

  // Plans outside the active window are removed unless their week is frozen.
  for (const [week, m] of byWeek) {
    if ((week < from || week > until) && !frozenWeeks.has(week)) {
      for (const p of m.values()) result.remove.push(p.id);
    }
  }

  const initial: Chain = { weight: ex.startWeight };
  let prev = new Map<number, Chain>();
  const logsByWeek = new Map<number, SetLog[]>();
  for (const l of logs) {
    const arr = logsByWeek.get(l.week) ?? [];
    arr.push(l);
    logsByWeek.set(l.week, arr);
  }

  for (let week = from; week <= until; week++) {
    const existing = byWeek.get(week) ?? new Map<number, SetPlan>();
    const next = new Map<number, Chain>();

    if (frozenWeeks.has(week)) {
      for (const [n, p] of existing) next.set(n, nextChain(p, chainFor(prev, n, initial)));
      if (week >= currentWeek) {
        const count = Math.max(0, Math.floor(setCountForWeek(ex, week)));
        const kept: number[] = [];
        for (const [n, p] of existing) {
          if (n > count && !loggedPlans.has(p.id)) result.remove.push(p.id);
          else kept.push(n);
        }
        let n = Math.max(0, ...kept);
        for (let have = kept.length; have < count; have++) {
          n++;
          // New set in a logged week: copy the goal of the last set this week.
          const chain = chainFor(next.size ? next : prev, n, initial);
          result.create.push({ week, setNumber: n, ...goalsFor(ex.metric, chain, range) });
        }
      }
    } else {
      const prevPlans = [...(byWeek.get(week - 1)?.values() ?? [])];
      let bump = 0;
      if (week > from && ex.metric === 'weight_reps') {
        if (ex.progression.type === 'fixed_increment') bump = ex.progression.increment;
        if (ex.progression.type === 'double_progression' && range && weekEarnedBump(prevPlans, logsByWeek.get(week - 1) ?? [], range, ex)) {
          bump = ex.progression.increment;
        }
      }
      const count = Math.max(0, Math.floor(setCountForWeek(ex, week)));
      for (let n = 1; n <= count; n++) {
        const base = week === from ? initial : chainFor(prev, n, initial);
        const chain: Chain = { ...base, weight: base.weight === undefined ? undefined : round(base.weight + bump) };
        const goals = goalsFor(ex.metric, chain, range);
        const p = existing.get(n);
        if (p) {
          if (!sameGoals(p, goals)) result.update.push({ id: p.id, goals });
          next.set(n, nextChain({ ...p, ...goals }, chain));
        } else {
          result.create.push({ week, setNumber: n, ...goals });
          next.set(n, chain);
        }
      }
      for (const [n, p] of existing) if (n > count) result.remove.push(p.id);
    }
    // A week with zero sets passes the previous chain through.
    prev = next.size > 0 ? next : prev;
  }
  return result;
}
