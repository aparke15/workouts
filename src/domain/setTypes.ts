import { round } from './numbers';
import { LAST_SET_TYPES, SET_TYPES, type Exercise, type LastSetType, type Metric, type SetLog, type SetPlan, type SetType } from './types';

/*
 * Set types: what kind of set a set was. A logged set carries its own type; a set not logged yet
 * (or skipped) gets the exercise's planned last-set type when it's the week's last set.
 * Each type has one fixed rule for what it counts toward (docs/specs/phase-25-set-types.md).
 */

const BY_METRIC: Record<Metric, readonly SetType[]> = {
  weight_reps: SET_TYPES,
  reps_only: ['warmup', 'failure', 'amrap'],
  time: ['warmup', 'failure'],
  interval: [],
};

/** The types a set of this metric can be logged as (normal aside). */
export const allowedTypes = (metric: Metric): SetType[] => [...BY_METRIC[metric]];

/** The types the last set of an exercise of this metric can be planned as (normal aside). */
export const allowedLastSet = (metric: Metric): LastSetType[] => LAST_SET_TYPES.filter((t) => BY_METRIC[metric].includes(t));

/** `lastSet` if an exercise of this metric allows it. An import or an old edit can leave one it doesn't. */
export const lastSetFor = (metric: Metric, lastSet: LastSetType | undefined): LastSetType | undefined => (lastSet && allowedLastSet(metric).includes(lastSet) ? lastSet : undefined);

type Planner = Pick<Exercise, 'id' | 'metric' | 'lastSet'>;
type Slot = Pick<SetPlan, 'exerciseId' | 'week' | 'setNumber'>;

/**
 * The type `plan` is planned as: the exercise's last-set type when it's the highest set number of
 * its week (among `weekPlans`, the live plans) and the metric allows it. Otherwise none.
 */
export function plannedType(ex: Planner, plan: Slot, weekPlans: readonly Slot[]): SetType | undefined {
  const lastSet = lastSetFor(ex.metric, ex.lastSet);
  if (!lastSet) return undefined;
  const last = Math.max(0, ...weekPlans.filter((p) => p.exerciseId === ex.id && p.week === plan.week).map((p) => p.setNumber));
  return plan.setNumber === last ? lastSet : undefined;
}

/** A set's type: as logged once it's done (a normal log stays normal), otherwise (open or skipped) as planned. */
export function typeOf(ex: Planner, plan: Slot, weekPlans: readonly Slot[], log?: Pick<SetLog, 'done' | 'type'>): SetType | undefined {
  return log?.done ? log.type : plannedType(ex, plan, weekPlans);
}

/** Records, e1RM, volume, sets per muscle, weekly sets, the calendar: everything but warm-ups. */
export const countsAsWork = (t?: SetType): boolean => t !== 'warmup';

/** Progression, the report, the logger's hit/miss, start-weight recommendations: not warm-ups or drops. */
export const judgedAgainstGoal = (t?: SetType): boolean => t !== 'warmup' && t !== 'drop';

/** The weight a drop set starts at: 80% of `from`, rounded down to the exercise's step (5 lb / 2.5 kg with none). */
export function dropWeight(from: number, ex: Pick<Exercise, 'progression'>): number {
  const { increment, unit } = ex.progression;
  const step = increment > 0 ? increment : unit === 'kg' ? 2.5 : 5;
  return Math.max(0, round(Math.floor(round((from * 0.8) / step)) * step));
}

/** The word for a type in the CSV. */
export const SET_TYPE_LABELS: Record<SetType, string> = { warmup: 'warm-up', drop: 'drop', failure: 'failure', amrap: 'amrap' };

/** The badge shown on a set of each type. */
export const SET_TYPE_BADGES: Record<SetType, { letter: string; label: string }> = {
  warmup: { letter: 'W', label: 'warm-up set' },
  drop: { letter: 'D', label: 'drop set' },
  failure: { letter: 'F', label: 'to failure' },
  amrap: { letter: '+', label: 'as many reps as possible' },
};
