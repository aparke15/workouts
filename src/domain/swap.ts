import { setCountForWeek } from './goals';
import type { Exercise, ID } from './types';

/*
 * A quick swap: the planned machine is taken, so today's open sets of an exercise are done as
 * another one, in this week only. The replacement is an exercise of its own (its logs, history and
 * records are under its own name), one week long, in the planned exercise's slot, pointing back
 * at it with `swapOf`. The planned exercise's set count for the week is cut to what it already
 * logged, so its open sets go; the program is otherwise unchanged, and so are its later weeks.
 *
 * Swapping a replacement again moves its open sets on the same way, still pointing at the
 * exercise that was planned. The sets an exercise gave up go back to it on undo, unswap or a
 * discarded workout (see `giverOf`).
 */

export type NewExercise = Omit<Exercise, 'id' | 'createdAt' | 'updatedAt'>;

/**
 * `ex` as a different exercise named `name`, in the same slot: what's per side is guessed afresh
 * from the name, the bar and notes don't apply, and a start weight is only for weight and reps.
 * Everything that describes the slot (metric, rep range, sets, progression, rest, superset, timer)
 * stays. A patch: spread it over `ex`, or write it to the exercise.
 */
export function asDifferentExercise(ex: Exercise, name: string, startWeight?: number): Partial<Exercise> & { name: string } {
  return { name: name.trim(), startWeight: ex.metric === 'weight_reps' ? startWeight : undefined, perSide: undefined, bar: undefined, notes: undefined };
}

/** Just after the planned slot: in front of the next exercise, in the same superset. */
const orderAfter = (ex: Exercise): number => ex.order + (ex.swapOf ? 0.01 : 0.5);

/**
 * The replacement for `planned`'s `openCount` open sets in `week`, done as `name`. No
 * progression: it's one week. Throws for a timer, or when nothing is left to swap.
 */
export function todaySwap(planned: Exercise, week: number, openCount: number, name: string, startWeight?: number): NewExercise {
  if (planned.metric === 'interval') throw new Error("a timer can't be swapped for today");
  if (openCount <= 0) throw new Error('no sets left to swap');
  return {
    programId: planned.programId,
    dayId: planned.dayId,
    order: orderAfter(planned),
    metric: planned.metric,
    repRange: planned.repRange,
    defaultSets: openCount,
    progression: { type: 'none', increment: planned.progression.increment, unit: planned.progression.unit },
    restSeconds: planned.restSeconds,
    weekSetCounts: {},
    activeFromWeek: week,
    activeUntilWeek: week,
    supersetId: planned.supersetId,
    swapOf: planned.swapOf ?? planned.id,
    ...asDifferentExercise(planned, name, startWeight),
  };
}

/** Whether an exercise is a one-week replacement made by a quick swap. */
export const isTodaySwap = (ex: Exercise): boolean => ex.swapOf !== undefined;

/** The week a replacement is for. */
export const swapWeek = (ex: Exercise): number => ex.activeFromWeek;

/** Live replacements for `plannedId`, by week (the latest in a week, if swapped again). */
export function swapsOf(exercises: Exercise[], plannedId: ID): Map<number, Exercise> {
  const out = new Map<number, Exercise>();
  const mine = exercises.filter((e) => e.swapOf === plannedId && e.deletedAt === undefined).sort((a, b) => a.order - b.order);
  for (const e of mine) out.set(swapWeek(e), e);
  return out;
}

/**
 * The exercise a replacement took its sets from: the one just before it in the same week's chain
 * (the planned exercise, or an earlier replacement of it). Undefined if that's gone.
 */
export function giverOf(replacement: Exercise, exercises: Exercise[]): Exercise | undefined {
  const plannedId = replacement.swapOf;
  if (!plannedId) return undefined;
  const week = swapWeek(replacement);
  return exercises
    .filter((e) => e.deletedAt === undefined && e.id !== replacement.id && (e.id === plannedId || (e.swapOf === plannedId && swapWeek(e) === week)) && e.order < replacement.order)
    .sort((a, b) => b.order - a.order)[0];
}

/** `ex`'s set counts with `week` set to `count`, leaving out a count that's the default anyway. */
export function withWeekCount(ex: Exercise, week: number, count: number): Record<number, number> {
  const counts = { ...ex.weekSetCounts, [week]: count };
  if (count === ex.defaultSets) delete counts[week];
  return counts;
}

/** `giver`'s counts with a replacement's sets for its week given back. */
export const countsGivenBack = (giver: Exercise, replacement: Exercise): Record<number, number> => {
  const week = swapWeek(replacement);
  return withWeekCount(giver, week, setCountForWeek(giver, week) + setCountForWeek(replacement, week));
};

