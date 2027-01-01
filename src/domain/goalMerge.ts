import type { Kind } from './kinds';
import type { BaseRecord, SetPlan } from './types';

/*
 * A set plan holds the goals the app works out and the goal someone set by hand (`override`),
 * which has a time of its own (`overrideAt`). Working goals out again makes the whole row newer
 * without anyone choosing a goal, so two versions of a set plan are merged: the goal from whoever
 * chose last, everything else from the version that wins. See docs/adr/0012.
 *
 * The database merges the same way (push_records in supabase/schema.sql), and so does the iPhone
 * app (GoalMerge.swift). fixtures/replication/goal-merge.json has the cases all three are tested with.
 */

/** When someone last set or cleared the goal by hand, or 0 if nobody has since goals got a time. */
export const goalTime = (p: SetPlan | undefined): number => (typeof p?.overrideAt === 'number' ? p.overrideAt : 0);

/** The time of a goal chosen at `t` in place of the ones in `over`: later than all of them, even on a slow clock. */
export const chosenAt = (t: number, ...over: (SetPlan | undefined)[]): number => Math.max(t, ...over.map((p) => goalTime(p) + 1));

/** Whether two versions have the same goal set by hand, or both have none. */
export function sameGoal(a: SetPlan | undefined, b: SetPlan | undefined): boolean {
  const [x, y] = [a?.override, b?.override];
  if (!x || !y) return !x && !y;
  return x.weight === y.weight && x.reps === y.reps && x.time === y.time && x.propagate === y.propagate;
}

/**
 * Two versions of one set plan as one. `base` is the version that wins as a whole (the newer);
 * it's returned as it is when it has the later goal too. A merged one is dated after both, so it
 * replaces them everywhere.
 */
export function mergePlans(base: SetPlan, other: SetPlan): SetPlan {
  if (base.deletedAt != null || other.deletedAt != null) return base;
  const [at, theirs] = [goalTime(base), goalTime(other)];
  // A goal chosen before the set was removed and planned again stays behind.
  if (other.createdAt !== base.createdAt && !(theirs > base.createdAt)) return base;
  const theirsIsLater = theirs > at;
  // An app from before goal times changed the goal and kept the time it found.
  const changedWithoutTime = theirs === at && at > 0 && !sameGoal(base, other);
  if (!theirsIsLater && !changedWithoutTime) return base;
  const newest = Math.max(base.updatedAt, other.updatedAt);
  const { override, ...rest } = base;
  const goal = theirsIsLater ? other.override : override;
  return { ...rest, ...(goal ? { override: goal } : {}), overrideAt: theirsIsLater ? theirs : Math.max(newest, at + 1), updatedAt: newest + 1 };
}

/** Negative when `a`'s goal was chosen before `b`'s. A tie goes to the newer row, then to the later id, so every app picks the same one. */
const byChoice = (a: SetPlan, b: SetPlan): number => goalTime(a) - goalTime(b) || a.updatedAt - b.updatedAt || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);

/**
 * For each set (exercise, week, set number) where someone set or cleared the goal by hand, the plan
 * with the choice made last. A program can have several live plans for one set, from phones that were
 * offline, but a copy has one (domain/programCopy.ts). The source itself doesn't go by the choice:
 * it lists them all, and planning it again keeps the first id. The iPhone app picks the same way
 * (GoalMerge.swift): fixtures/replication/copied-goals.json has the cases.
 */
export function choicePerSet(plans: SetPlan[]): SetPlan[] {
  const kept = new Map<string, SetPlan>();
  for (const p of plans) {
    if (!p.override && goalTime(p) === 0) continue;
    const set = JSON.stringify([p.exerciseId, p.week, p.setNumber]);
    const other = kept.get(set);
    if (!other || byChoice(p, other) > 0) kept.set(set, p);
  }
  return [...kept.values()];
}

/** `picked` over `other`, as someone decided at `t`: newer than both, and a choice of goal if the goals differ. */
export function pickPlan(picked: SetPlan, other: SetPlan, t: number): SetPlan {
  const at = sameGoal(picked, other) ? Math.max(goalTime(picked), goalTime(other)) : chosenAt(t, picked, other);
  return { ...picked, ...(at ? { overrideAt: at } : {}), updatedAt: Math.max(t, picked.updatedAt + 1, other.updatedAt + 1) };
}

/** Two versions of one record as one. `base` wins, whole for every kind but a set plan (mergePlans). */
export const mergeVersions = (kind: Kind, base: BaseRecord, other: BaseRecord): BaseRecord => (kind === 'setPlans' ? mergePlans(base as SetPlan, other as SetPlan) : base);

/**
 * What to keep of a record the server didn't take as sent: its answer, unless that dropped a later
 * choice of ours. Only a database that doesn't merge yet does that, and the choice is put back to
 * go up again. One that merges has already taken our goal if it was the later one. With a clock
 * far ahead it gave the goal its own time: ours is then past even the answer's `updatedAt`, and
 * sending it again would never end.
 */
export function mergeAnswer(kind: Kind, answer: BaseRecord, sent: BaseRecord): BaseRecord {
  if (kind !== 'setPlans') return answer;
  const [theirs, ours] = [answer as SetPlan, sent as SetPlan];
  const clamped = sameGoal(theirs, ours) && goalTime(theirs) > 0 && goalTime(ours) > theirs.updatedAt;
  return clamped ? answer : mergePlans(theirs, ours);
}
