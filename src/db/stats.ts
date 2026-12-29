import { goalResult, effectiveGoal, type GoalResult } from '../domain/goals';
import { BUILT_IN, findInLibrary, historyKey } from '../domain/library';
import { countedOnce, liveTraining } from '../domain/training';
import { countsAsWork, judgedAgainstGoal } from '../domain/setTypes';
import { buildHistories, convert, newRecords, recordsOf, type NewRecord, type StatsInput } from '../domain/stats';
import type { Exercise, ID } from '../domain/types';
import type { Actuals } from './repo';
import { latestPerPlan, logSet, tx } from './repo';
import { db, now } from './db';

const live = <T extends { deletedAt?: number }>(rows: T[]) => rows.filter((r) => r.deletedAt === undefined);

/** Everything the progress screens need, from this space's live records: a deleted program's training is left out (see liveTraining), and training kept in a device copy too counts once. */
export async function loadStatsInput(): Promise<StatsInput> {
  const [programs, days, exercises, logs, workouts] = await Promise.all([
    db.programs.toArray(),
    db.days.toArray(),
    db.exercises.toArray(),
    db.setLogs.toArray(),
    db.workouts.toArray(),
  ]);
  const training = liveTraining(programs, workouts, logs);
  return { programs: live(programs), days: live(days), exercises, logs: countedOnce(latestPerPlan(training.logs)), workouts: countedOnce(training.workouts) };
}

/** What logging a set came to: the records it beat, and how it compared with its goal. */
export interface SetOutcome {
  /** Empty when the set was already logged (an edit), skipped, or the exercise has no earlier days. */
  records: NewRecord[];
  goal: GoalResult;
}

/**
 * Logs a set and says how it went. Records are read before the set is saved, and only from
 * earlier days: so the new set isn't compared with itself, the first time you do an exercise
 * isn't a string of "records", and today's sets don't compete. Only the exercise's own history
 * (every exercise with the same history key, across programs) is read. A warm-up is never a
 * record; a warm-up or drop set isn't judged against its goal ('skipped', so no cheer).
 */
export async function logSetWithOutcome(planId: ID, actual: Actuals, done = true): Promise<SetOutcome> {
  return tx(async () => {
    const plan = await db.setPlans.get(planId);
    const ex = plan && (await db.exercises.get(plan.exerciseId));
    const goal = plan && ex && judgedAgainstGoal(actual.type) ? goalResult(ex.metric, effectiveGoal(plan), { done, actualWeight: actual.weight, actualReps: actual.reps, actualTime: actual.time }) : 'skipped';
    const isNew = live(await db.setLogs.where('setPlanId').equals(planId).toArray()).length === 0;
    const check = plan && ex && done && isNew && countsAsWork(actual.type) ? await recordsBefore(ex, now()) : undefined;
    await logSet(planId, actual, done);
    return { records: check?.(actual) ?? [], goal };
  });
}

/** Given what's about to be logged, which records from days before `at` it beats. */
async function recordsBefore(ex: Exercise, at: number): Promise<(a: Actuals) => NewRecord[]> {
  const d = new Date(at);
  const today = new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const key = historyKey(ex.name, ex.metric);
  // No index on names, so every exercise is read; its logs and programs are read by id.
  const exercises = (await db.exercises.toArray()).filter((e) => typeof e.name === 'string' && historyKey(e.name, e.metric) === key);
  const programIds = [...new Set(exercises.map((e) => e.programId))];
  const [programs, logs] = await Promise.all([
    db.programs.bulkGet(programIds),
    db.setLogs.where('exerciseId').anyOf(exercises.map((e) => e.id)).toArray(),
  ]);
  const earlier = countedOnce(latestPerPlan(live(logs))).filter((l) => l.date < today);
  const h = buildHistories({ programs: live(programs.filter((p) => p !== undefined)), days: [], exercises, logs: earlier, workouts: [] }).get(key);
  const before = h ? recordsOf(h) : {};
  const unit = h?.unit ?? ex.progression.unit;
  const plyometric = findInLibrary(ex.name, BUILT_IN)?.plyometric !== undefined;
  return (a) =>
    newRecords(ex.metric, before, { weight: a.weight === undefined ? undefined : Math.round(convert(a.weight, ex.progression.unit, unit) * 10) / 10, reps: a.reps, time: a.time, rounds: a.rounds, type: a.type }, plyometric);
}
