import { asDifferentExercise, countsGivenBack, giverOf, todaySwap, withWeekCount } from '../domain/swap';
import type { Exercise, ID } from '../domain/types';
import { db, newId, now } from './db';
import { mustLoad, regenerate, tx, type FullProgram } from './repo';

/*
 * Swaps (see GLOSSARY.md and domain/swap.ts). A permanent swap: another exercise takes an
 * exercise's slot from the first week with nothing logged on it. A quick swap: today's open sets
 * are done as another exercise, this week only, by a one-week replacement.
 *
 * `swap`, `quickSwap` and `unswap` each run in their own transaction and regenerate.
 * `undoQuickSwapsSince` runs inside the caller's (discarding a workout) and leaves regenerating
 * to it.
 */

const live = <T extends { deletedAt?: number }>(rows: T[]) => rows.filter((r) => r.deletedAt === undefined);

const nothingLoggedOn = (full: FullProgram, ex: Exercise): boolean => !full.logs.some((l) => l.exerciseId === ex.id);

/** Nothing was logged on it, so it just becomes the other exercise. */
async function becomeOther(ex: Exercise, name: string, startWeight: number | undefined): Promise<ID> {
  await db.exercises.update(ex.id, { ...asDifferentExercise(ex, name, startWeight), updatedAt: now() });
  await regenerate(ex.programId);
  return ex.id;
}

/**
 * The permanent swap: `name` takes the exercise's slot from the first week with nothing logged on
 * it; the old exercise keeps its history (and name) for the weeks it was done. Refused for a quick
 * swap's replacement: it stands in for one week only, so the planned exercise is the one to swap.
 */
export async function swap(exerciseId: ID, name: string, startWeight?: number): Promise<ID> {
  return tx(async () => {
    const ex = await db.exercises.get(exerciseId);
    if (!ex) throw new Error('exercise not found');
    if (ex.swapOf !== undefined) {
      const planned = (await db.exercises.get(ex.swapOf))?.name ?? 'the planned exercise';
      throw new Error(`this stands in for ${planned} for one week; swap ${planned} instead`);
    }
    const full = await mustLoad(ex.programId);
    if (nothingLoggedOn(full, ex)) return becomeOther(ex, name, startWeight);
    const loggedThisWeek = full.logs.some((l) => l.exerciseId === ex.id && l.week === full.currentWeek);
    const fromWeek = Math.max(ex.activeFromWeek, full.currentWeek + (loggedThisWeek ? 1 : 0));
    if (fromWeek > full.program.weeks) throw new Error('no weeks left to swap into');
    const t = now();
    const nid = newId();
    await db.exercises.add({ ...ex, ...asDifferentExercise(ex, name, startWeight), id: nid, activeFromWeek: fromWeek, replacedById: undefined, createdAt: t, updatedAt: t });
    await db.exercises.update(ex.id, { activeUntilWeek: fromWeek - 1, replacedById: nid, updatedAt: t });
    await regenerate(ex.programId);
    return nid;
  });
}

/**
 * The quick swap: this week's open sets of an exercise are done as `name` instead, this week
 * only. Sets already logged stay where they are. A replacement with nothing logged on it just
 * becomes the other exercise (the planned exercise stays in the program). Returns the exercise to
 * log now.
 */
export async function quickSwap(exerciseId: ID, week: number, name: string, startWeight?: number): Promise<ID> {
  return tx(async () => {
    const ex = await db.exercises.get(exerciseId);
    if (!ex || ex.deletedAt !== undefined) throw new Error('exercise not found');
    const full = await mustLoad(ex.programId);
    if (full.program.endedAt !== undefined) throw new Error('this program has ended');
    if (week < full.currentWeek) throw new Error('only this week or later can be swapped');
    if (ex.swapOf !== undefined && nothingLoggedOn(full, ex)) return becomeOther(ex, name, startWeight);
    const logged = new Set(full.logs.filter((l) => l.exerciseId === ex.id).map((l) => l.setPlanId));
    const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week);
    const open = plans.filter((p) => !logged.has(p.id));
    const t = now();
    const nid = newId();
    await db.exercises.add({ ...todaySwap(ex, week, open.length, name, startWeight), id: nid, createdAt: t, updatedAt: t });
    await db.exercises.update(ex.id, { weekSetCounts: withWeekCount(ex, week, plans.length - open.length), updatedAt: t });
    // Its open sets go, wherever they are among the logged ones.
    for (const p of open) await db.setPlans.update(p.id, { deletedAt: t, updatedAt: t });
    await regenerate(ex.programId);
    return nid;
  });
}

/** Gives a replacement's sets back to the exercise it took them from (before it's deleted). */
async function giveBack(replacement: Exercise, t: number): Promise<Exercise | undefined> {
  const giver = giverOf(replacement, live(await db.exercises.where('dayId').equals(replacement.dayId).toArray()));
  if (giver) await db.exercises.update(giver.id, { weekSetCounts: countsGivenBack(giver, replacement), updatedAt: t });
  return giver;
}

/** Undoes a quick swap with nothing logged on it yet: the exercise it took its sets from gets them back. */
export async function unswap(replacementId: ID): Promise<ID | undefined> {
  return tx(async () => {
    const r = await db.exercises.get(replacementId);
    if (!r || r.deletedAt !== undefined || !r.swapOf) return undefined;
    if ((await db.setLogs.where('exerciseId').equals(r.id).filter((l) => l.deletedAt === undefined).count()) > 0) throw new Error('sets are logged on it');
    const t = now();
    const giver = await giveBack(r, t);
    await db.exercises.update(r.id, { deletedAt: t, updatedAt: t });
    await regenerate(r.programId);
    return giver?.id;
  });
}

/**
 * For a discarded workout: the quick swaps made on its day and week since it started are undone.
 * Their sets are given back newest replacement first (so a chain unwinds to the planned
 * exercise), then the replacements are deleted at `t`. Runs inside the caller's transaction and
 * doesn't regenerate.
 */
export async function undoQuickSwapsSince(workout: { dayId: ID; week: number; startedAt: number }, t: number): Promise<void> {
  const made = live(await db.exercises.where('dayId').equals(workout.dayId).toArray())
    .filter((e) => e.swapOf !== undefined && e.activeFromWeek === workout.week && e.activeUntilWeek === workout.week && e.createdAt >= workout.startedAt)
    .sort((a, b) => b.order - a.order);
  for (const r of made) {
    const fresh = await db.exercises.get(r.id);
    if (fresh) await giveBack(fresh, t);
  }
  for (const r of made) await db.exercises.update(r.id, { deletedAt: t, updatedAt: t });
}
