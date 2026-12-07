import type { Exercise, ID } from './types';

/**
 * Supersets: two or more exercises next to each other on a day, done one set of each in turn,
 * resting only after each round. They share `Exercise.supersetId`; the same id on exercises that
 * aren't next to each other (in the day's order, for the week shown) makes separate supersets.
 */

/** Whether `a` and the exercise right after it, `b`, are in one superset. */
const linked = (a: Exercise | undefined, b: Exercise | undefined): boolean => a?.supersetId !== undefined && a.supersetId === b?.supersetId;

/** The day's exercises (in order) grouped: a superset is one group, any other exercise is a group of one. */
export function groupSupersets<T extends Exercise>(sorted: T[]): T[][] {
  const groups: T[][] = [];
  sorted.forEach((e, i) => {
    const last = groups[groups.length - 1];
    if (last && linked(sorted[i - 1], e)) last.push(e);
    else groups.push([e]);
  });
  return groups;
}

/** The superset `exerciseId` is in, in order, or undefined if it's on its own. */
export function supersetOf<T extends Exercise>(sorted: T[], exerciseId: ID): T[] | undefined {
  const group = groupSupersets(sorted).find((g) => g.some((e) => e.id === exerciseId));
  return group && group.length > 1 ? group : undefined;
}

/** Whether the exercise at `index` is in a superset with the one after it. */
export const isLinkedToNext = (sorted: Exercise[], index: number): boolean => linked(sorted[index], sorted[index + 1]);

/**
 * Links (or unlinks) the exercise at `index` with the one after it. Returns the exercises whose
 * `supersetId` changes, and to what: an exercise left on its own has none.
 */
export function linkToNext(sorted: Exercise[], index: number, link: boolean, newId: () => ID): Map<ID, ID | undefined> {
  const links = sorted.slice(0, -1).map((_, i) => (i === index ? link : isLinkedToNext(sorted, i)));
  const changes = new Map<ID, ID | undefined>();
  const used = new Set<ID>();
  let start = 0;
  for (let i = 0; i < sorted.length; i++) {
    if (links[i]) continue;
    const run = sorted.slice(start, i + 1);
    start = i + 1;
    let id: ID | undefined;
    if (run.length > 1) {
      id = run.map((e) => e.supersetId).find((s) => s !== undefined && !used.has(s)) ?? newId();
      used.add(id);
    }
    for (const e of run) if (e.supersetId !== id) changes.set(e.id, id);
  }
  return changes;
}

/**
 * What comes after logging a set of `exerciseId` in `superset`: the next exercise in this round
 * with a set to do (no rest), or once the round is done, the first with a set left (rest first).
 * No `next` when every set of the superset is done. `hasSetLeft` should already count the set
 * just logged as done.
 */
export function afterSupersetSet(superset: Exercise[], exerciseId: ID, hasSetLeft: (exerciseId: ID) => boolean): { next?: Exercise; rest: boolean } {
  const at = superset.findIndex((e) => e.id === exerciseId);
  const inRound = superset.slice(at + 1).find((e) => hasSetLeft(e.id));
  if (inRound) return { next: inRound, rest: false };
  const nextRound = superset.find((e) => hasSetLeft(e.id));
  return nextRound ? { next: nextRound, rest: true } : { rest: false };
}

/** A superset's rest after each round: the longest any of its exercises asks for. */
export const supersetRest = (superset: Exercise[]): number => Math.max(0, ...superset.map((e) => e.restSeconds));

/**
 * How a program sheet names supersets: the day's groups lettered in order, and a superset's
 * exercises numbered (A, B1, B2, C). Only exercises in a superset get a label.
 */
export function supersetLabels(sorted: Exercise[]): Map<ID, string> {
  const labels = new Map<ID, string>();
  groupSupersets(sorted).forEach((g, i) => {
    if (g.length > 1) g.forEach((e, j) => labels.set(e.id, `${String.fromCharCode(65 + (i % 26))}${j + 1}`));
  });
  return labels;
}
