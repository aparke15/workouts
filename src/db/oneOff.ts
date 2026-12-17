import { setCountForWeek } from '../domain/goals';
import { historyKey } from '../domain/library';
import { ONE_OFFS_ID, ONE_OFF_WEEK } from '../domain/oneOff';
import { countsAsWork } from '../domain/setTypes';
import type { Day, Exercise, ID, Unit } from '../domain/types';
import { liftsOf } from '../domain/templateInfo';
import { LIMITS } from '../domain/validate';
import { db, newId, now } from './db';
import { latestPerPlan, regenerate, tx } from './repo';
import { startWeightRecommendations, suggestedWeight } from './startWeights';
import { exerciseInput, progressionIn } from './templates';
import { currentSession, startWorkout } from './workout';
import type { WorkoutTemplate } from './workoutTemplates';

/*
 * One-off workouts (see domain/oneOff.ts): starting one, blank, with the exercises of an earlier
 * one, or from a workout template. Logging, ending and discarding it go through db/workout.ts like any workout.
 */

const live = <T extends { deletedAt?: number }>(rows: T[]) => rows.filter((r) => r.deletedAt === undefined);

/** Makes sure this space has its one-offs program (put back if it was ever deleted). */
async function ensureOneOffsProgram(t: number): Promise<void> {
  const p = await db.programs.get(ONE_OFFS_ID);
  if (p && p.deletedAt === undefined) return;
  if (p) await db.programs.update(ONE_OFFS_ID, { deletedAt: undefined, updatedAt: t });
  else await db.programs.add({ id: ONE_OFFS_ID, name: 'one-off', weeks: 1, isTemplate: false, notes: '', createdAt: t, updatedAt: t });
}

/** An earlier one-off, to start another like it. */
export interface PastOneOff {
  dayId: ID;
  name: string;
  /** When it was done (or started). */
  at: number;
  exercises: string[];
}

/** Earlier one-offs with exercises, newest first. */
export async function pastOneOffs(limit = 5): Promise<PastOneOff[]> {
  if ((await db.programs.get(ONE_OFFS_ID))?.deletedAt !== undefined) return [];
  const [days, exercises, workouts] = await Promise.all([
    db.days.where('programId').equals(ONE_OFFS_ID).toArray(),
    db.exercises.where('programId').equals(ONE_OFFS_ID).toArray(),
    db.workouts.where('programId').equals(ONE_OFFS_ID).toArray(),
  ]);
  const ended = new Map(live(workouts).map((w) => [w.dayId, w.endedAt]));
  return live(days)
    .map((d) => ({
      dayId: d.id,
      name: d.name,
      at: ended.get(d.id) ?? d.createdAt,
      exercises: live(exercises)
        .filter((e) => e.dayId === d.id && !e.replacedById && setCountForWeek(e, ONE_OFF_WEEK) > 0)
        .sort((a, b) => a.order - b.order)
        .map((e) => e.name),
    }))
    .filter((d) => d.exercises.length > 0)
    .sort((a, b) => b.at - a.at)
    .slice(0, limit);
}

/** The heaviest weight done in a set of this exercise, to aim for next time. */
async function heaviestDone(ex: Exercise): Promise<number | undefined> {
  const logs = latestPerPlan(live(await db.setLogs.where('exerciseId').equals(ex.id).toArray()));
  const weights = logs.filter((l) => l.done && countsAsWork(l.type) && l.actualWeight !== undefined).map((l) => l.actualWeight!);
  return weights.length ? Math.max(...weights) : undefined;
}

/** A new day of the one-offs program, after the others. */
async function addOneOffDay(day: Pick<Day, 'type' | 'notes'> & { name: string }, t: number): Promise<ID> {
  await ensureOneOffsProgram(t);
  const days = live(await db.days.where('programId').equals(ONE_OFFS_ID).toArray());
  const dayId = newId();
  const name = day.name.trim().slice(0, LIMITS.name) || 'workout';
  await db.days.add({
    id: dayId,
    programId: ONE_OFFS_ID,
    name,
    type: day.type,
    order: Math.max(-1, ...days.map((d) => d.order)) + 1,
    ...(day.notes ? { notes: day.notes } : {}),
    createdAt: t,
    updatedAt: t,
  });
  return dayId;
}

/**
 * Starts a one-off from a workout template: a new day of the one-offs program with its exercises,
 * and the workout in progress on it, aiming at the weights history suggests (suggestedWeight). Refused
 * while another workout is in progress: unlike the one-off sheet, its screen can be open during one.
 */
export async function startWorkoutTemplate(tpl: WorkoutTemplate, unit: Unit, t = now()): Promise<ID> {
  const lifts = liftsOf({ days: [{ name: tpl.name, exercises: tpl.exercises }] }).map((l) => ({ ...l, progression: progressionIn(l.progression, unit) }));
  return tx(async () => {
    if (await currentSession()) throw new Error('a workout is already in progress. end it first.');
    const recs = await startWeightRecommendations(lifts);
    const dayId = await addOneOffDay({ name: tpl.name, type: tpl.programType === 'cardio' ? 'cardio' : 'strength', notes: tpl.about }, t);
    let supersetId: ID | undefined;
    for (const [order, x] of tpl.exercises.entries()) {
      // Linked to the one before it, or starting a superset of its own.
      supersetId = tpl.exercises[order - 1]?.supersetWithNext ? supersetId : x.supersetWithNext ? newId() : undefined;
      const startWeight = x.metric === 'weight_reps' ? suggestedWeight(recs.get(historyKey(x.name, x.metric))) : undefined;
      await db.exercises.add({
        ...exerciseInput(x, unit),
        id: newId(),
        programId: ONE_OFFS_ID,
        dayId,
        order,
        weekSetCounts: {},
        activeFromWeek: ONE_OFF_WEEK,
        createdAt: t,
        updatedAt: t,
        ...(startWeight !== undefined ? { startWeight } : {}),
        ...(supersetId ? { supersetId } : {}),
      });
    }
    await regenerate(ONE_OFFS_ID);
    await startWorkout(ONE_OFFS_ID, dayId, ONE_OFF_WEEK, t);
    return dayId;
  });
}

/**
 * Starts a one-off workout: a new day of the one-offs program, empty or with a copy of an
 * earlier one-off's exercises (same sets, aiming at the heaviest weight done last time), and the
 * workout in progress on it.
 */
export async function startOneOff(input: { name: string; from?: ID }, t = now()): Promise<ID> {
  return tx(async () => {
    const source = input.from ? await db.days.get(input.from) : undefined;
    const dayId = await addOneOffDay({ name: input.name, type: source?.type ?? 'strength', notes: source?.notes }, t);
    if (input.from) {
      const exercises = live(await db.exercises.where('dayId').equals(input.from).toArray())
        // One swapped for another that day has no sets left: what was done is its replacement.
        .filter((e) => e.programId === ONE_OFFS_ID && !e.replacedById && setCountForWeek(e, ONE_OFF_WEEK) > 0)
        .sort((a, b) => a.order - b.order);
      const supersets = new Map<ID, ID>();
      for (const [order, ex] of exercises.entries()) {
        const weight = ex.metric === 'weight_reps' ? ((await heaviestDone(ex)) ?? ex.startWeight) : ex.startWeight;
        const supersetId = ex.supersetId && (supersets.get(ex.supersetId) ?? supersets.set(ex.supersetId, newId()).get(ex.supersetId));
        const copy: Exercise = {
          id: newId(),
          programId: ONE_OFFS_ID,
          dayId,
          name: ex.name,
          order,
          metric: ex.metric,
          repRange: ex.repRange,
          defaultSets: setCountForWeek(ex, ONE_OFF_WEEK),
          progression: ex.progression,
          restSeconds: ex.restSeconds,
          weekSetCounts: {},
          activeFromWeek: ONE_OFF_WEEK,
          createdAt: t,
          updatedAt: t,
          ...(weight !== undefined ? { startWeight: weight } : {}),
          ...(ex.timer ? { timer: ex.timer } : {}),
          ...(ex.perSide ? { perSide: ex.perSide } : {}),
          ...(ex.bar ? { bar: ex.bar } : {}),
          ...(ex.lastSet ? { lastSet: ex.lastSet } : {}),
          ...(supersetId ? { supersetId } : {}),
          ...(ex.notes ? { notes: ex.notes } : {}),
        };
        await db.exercises.add(copy);
      }
      await regenerate(ONE_OFFS_ID);
    }
    await startWorkout(ONE_OFFS_ID, dayId, ONE_OFF_WEEK, t);
    return dayId;
  });
}
