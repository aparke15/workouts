import { copyDepth, isCopiedId, originOf } from './ids';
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


/**
 * Training kept both in a program and in a device copy of it (domain/deviceCopy.ts) happened once:
 * of live records copied from the same one, only the original counts, or the nearest copy where
 * it's gone. A done set counts over a skipped one. For totals across programs; each program still
 * shows all of its own.
 */
export function countedOnce<T extends Pick<Workout | SetLog, 'id'> & { done?: boolean }>(rows: T[]): T[] {
  if (!rows.some((r) => isCopiedId(r.id))) return rows;
  const best = new Map<string, T>();
  const better = (a: T, b: T) =>
    Number(b.done === false) - Number(a.done === false) || copyDepth(b.id) - copyDepth(a.id) || (a.id < b.id ? 1 : -1);
  for (const r of rows) {
    const k = originOf(r.id);
    const b = best.get(k);
    if (!b || better(r, b) > 0) best.set(k, r);
  }
  return rows.filter((r) => best.get(originOf(r.id)) === r);
}
