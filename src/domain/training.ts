import type { Program, SetLog, Workout } from './types';

/*
 * Which training counts. A workout or logged set counts only while it and its program are live:
 * deleting a program hides its training everywhere (calendar, a trainer's client overview,
 * progress) without touching the training itself, so restoring the program brings it all back.
 * Ending a program is how to keep it and its history.
 */

type Training = Pick<Workout | SetLog, 'programId' | 'deletedAt'>;

export function liveTraining<W extends Training, L extends Training>(
  programs: Pick<Program, 'id' | 'deletedAt'>[],
  workouts: W[],
  logs: L[],
): { workouts: W[]; logs: L[] } {
  const live = new Set(programs.filter((p) => p.deletedAt === undefined).map((p) => p.id));
  const counts = (x: Training) => x.deletedAt === undefined && live.has(x.programId);
  return { workouts: workouts.filter(counts), logs: logs.filter(counts) };
}

