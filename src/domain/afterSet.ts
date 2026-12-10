import { plannedType } from './setTypes';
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

export interface AfterSet {
  /** Start this rest, stop any rest running, or keep it as it is. */
  rest: { seconds: number; label: string } | 'stop' | 'keep';
  /** The exercise to go straight to; left out when it's this one. */
  next?: ID;
  /** Whether to celebrate the set. */
  cheer: boolean;
}

/**
 * What happens once a set of `exerciseId` (set plan `planId`) is logged or skipped: the rest, where
 * to go next, and whether to celebrate. `logged` is the logged set plans from before this set; `edit`
 * says the set was already logged. See GLOSSARY.md for Rest.
 */
export function afterSet(input: DayState & { exerciseId: ID; planId: ID; edit: boolean; done: boolean }): AfterSet {
  const { day, exerciseId, planId, edit, done } = input;
  if (edit) return { rest: 'keep', cheer: false };
  const after = { plans: input.plans, logged: new Set([...input.logged, planId]) };
  const left = (e: Exercise) => hasSetLeft(after, e.id);
  const cheer = done;
  const resting = (): AfterSet['rest'] => {
    const { seconds, label } = restFor(day, exerciseId);
    return seconds > 0 ? { seconds, label } : 'stop';
  };

  const superset = supersetOf(day, exerciseId);
  if (superset) {
    // Straight on to the next exercise in the round; once it's over, rest and start the next one.
    const inRound = superset.slice(superset.findIndex((e) => e.id === exerciseId) + 1).find(left);
    if (inRound) return { rest: 'stop', next: inRound.id, cheer };
    const nextRound = superset.find(left);
    if (nextRound) return { rest: resting(), ...(nextRound.id !== exerciseId && { next: nextRound.id }), cheer };
  }
  // A planned drop set comes straight after the set before it: no rest.
  const ex = day.find((e) => e.id === exerciseId);
  const nextOpen = input.plans.filter((p) => p.exerciseId === exerciseId && !after.logged.has(p.id)).sort((a, b) => a.setNumber - b.setNumber)[0];
  if (ex && nextOpen && plannedType(ex, nextOpen, input.plans) === 'drop') return { rest: 'stop', cheer };
  return { rest: day.some(left) ? resting() : 'stop', cheer };
}
