import { historyKey } from '../domain/library';
import { buildHistories, convert, newRecords, recordsOf, type NewRecord, type StatsInput } from '../domain/stats';
import type { Exercise } from '../domain/types';
import type { Actuals } from './repo';
import { latestPerPlan } from './repo';
import { db } from './db';

/** Everything the progress screens need, from this space's live records. */
export async function loadStatsInput(): Promise<StatsInput> {
  const [programs, days, exercises, logs, workouts] = await Promise.all([
    db.programs.toArray(),
    db.days.toArray(),
    db.exercises.toArray(),
    db.setLogs.toArray(),
    db.workouts.toArray(),
  ]);
  const live = <T extends { deletedAt?: number }>(rows: T[]) => rows.filter((r) => r.deletedAt === undefined);
  return { programs: live(programs), days: live(days), exercises, logs: latestPerPlan(live(logs)), workouts: live(workouts) };
}

/**
 * Called just before a new set is saved: resolves to a function that, given what was logged,
 * says which records it beats. Only sets from earlier days count as the record to beat, so the
 * first time you do an exercise isn't a string of "records", and today's sets don't compete.
 */
export async function recordChecker(ex: Exercise, at = Date.now()): Promise<(a: Actuals) => NewRecord[]> {
  const d = new Date(at);
  const today = new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const input = await loadStatsInput();
  const h = buildHistories({ ...input, logs: input.logs.filter((l) => l.date < today) }).get(historyKey(ex.name, ex.metric));
  const before = h ? recordsOf(h) : {};
  const unit = h?.unit ?? ex.progression.unit;
  return (a) =>
    newRecords(ex.metric, before, { weight: a.weight === undefined ? undefined : Math.round(convert(a.weight, ex.progression.unit, unit) * 10) / 10, reps: a.reps, time: a.time, rounds: a.rounds });
}
