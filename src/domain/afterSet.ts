import { supersetOf, supersetRest } from './superset';
import type { Exercise, ID, SetPlan } from './types';

/**
 * What happens after a set is logged: where the "next" button goes and how long to rest.
 * See GLOSSARY.md for Superset, Round and Rest.
 */

export interface DayState {
  /** The day's exercises, sorted for the week (`sortedExercisesFor`). */
  day: Exercise[];
  /** This week's set plans. */
  plans: SetPlan[];
  /** The ids of the set plans that are logged. */
  logged: ReadonlySet<ID>;
}

/** Whether `exerciseId` has a set left: a set plan that isn't logged. */
const hasSetLeft = ({ plans, logged }: Pick<DayState, 'plans' | 'logged'>, exerciseId: ID): boolean => plans.some((p) => p.exerciseId === exerciseId && !logged.has(p.id));

/** The exercise to go to once `exerciseId`'s sets are done: its superset's others first, then the day's. */
export function nextExercise(state: DayState & { exerciseId: ID }): Exercise | undefined {
  const { day, exerciseId } = state;
  const open = (e: Exercise) => e.id !== exerciseId && hasSetLeft(state, e.id);
  return supersetOf(day, exerciseId)?.find(open) ?? day.find(open);
}

export interface Rest {
  seconds: number;
  label: string;
  /** A superset rests once per round, not after each set. */
  perRound: boolean;
}

/** The rest after a set of `exerciseId`: a superset's longest, labelled "squat + press", or the exercise's own. */
export function restFor(day: Exercise[], exerciseId: ID): Rest {
  const superset = supersetOf(day, exerciseId);
  if (superset) return { seconds: supersetRest(superset), label: superset.map((e) => e.name).join(' + '), perRound: true };
  const ex = day.find((e) => e.id === exerciseId);
  return { seconds: ex?.restSeconds ?? 0, label: ex?.name ?? '', perRound: false };
}
