import type { ID, Workout } from '../domain/types';
import { db, getSetting, newId, now, shownSpaceId, type LiftDB } from './db';
import { finishDay, regenerate, tx } from './repo';

/*
 * The workout in progress on this phone: which day, when it started, and time spent paused.
 * Kept in local settings (not synced): it's this phone's stopwatch. When it ends, a Workout
 * record is saved, and that one syncs (it marks the calendar).
 *
 * It belongs to the space the phone showed when it started. Switching to another space keeps
 * it (hidden there), so switching back finds it still running; leaving that space, being removed
 * from it or deleting it clears it (sync/spaceLifecycle.ts).
 */

export interface WorkoutSession {
  programId: ID;
  dayId: ID;
  week: number;
  startedAt: number;
  /** Set while paused. */
  pausedAt?: number;
  /** Total time spent in earlier pauses. */
  pausedMs: number;
  /** The space it belongs to. Missing if it started while the phone showed none (or before this was kept). */
  spaceId?: ID;
}

export const SESSION_KEY = 'workout.current';

/** The workout in progress on this phone, whichever space it belongs to. */
export async function storedSession(d: LiftDB = db): Promise<WorkoutSession | undefined> {
  const raw = await getSetting(SESSION_KEY, d);
  if (!raw) return undefined;
  try {
    const s = JSON.parse(raw) as Partial<WorkoutSession>;
    if (typeof s.programId !== 'string' || typeof s.dayId !== 'string' || typeof s.week !== 'number' || typeof s.startedAt !== 'number') return undefined;
    const spaceId = typeof s.spaceId === 'string' ? s.spaceId : undefined;
    return { programId: s.programId, dayId: s.dayId, week: s.week, startedAt: s.startedAt, pausedAt: s.pausedAt, pausedMs: s.pausedMs ?? 0, ...(spaceId ? { spaceId } : {}) };
  } catch {
    return undefined;
  }
}

/** The workout in progress in the space this phone shows (one that isn't tagged with a space counts as this one's). */
export async function currentSession(d: LiftDB = db): Promise<WorkoutSession | undefined> {
  const s = await storedSession(d);
  if (!s || s.spaceId === undefined) return s;
  return s.spaceId === (await shownSpaceId(d)) ? s : undefined;
}

export const saveSession = (s: WorkoutSession | undefined, d: LiftDB = db) =>
  s ? d.settings.put({ key: SESSION_KEY, value: JSON.stringify(s) }) : d.settings.delete(SESSION_KEY);
const save = (s: WorkoutSession | undefined) => saveSession(s);

/** Time spent working out so far (pauses don't count). */
export const activeMs = (s: WorkoutSession, at = now()): number => Math.max(0, (s.pausedAt ?? at) - s.startedAt - s.pausedMs);

export async function startWorkout(programId: ID, dayId: ID, week: number, t = now()): Promise<void> {
  const spaceId = await shownSpaceId();
  await save({ programId, dayId, week, startedAt: t, pausedMs: 0, ...(spaceId ? { spaceId } : {}) });
}

export async function pauseWorkout(t = now()): Promise<void> {
  await tx(async () => {
    const s = await currentSession();
    if (s && s.pausedAt === undefined) await save({ ...s, pausedAt: t });
  });
}

export async function resumeWorkout(t = now()): Promise<void> {
  await tx(async () => {
    const s = await currentSession();
    if (s?.pausedAt !== undefined) await save({ ...s, pausedAt: undefined, pausedMs: s.pausedMs + (t - s.pausedAt) });
  });
}

/** Ends the session and saves the finished workout. */
async function complete(s: WorkoutSession, t: number): Promise<Workout> {
  const end = s.pausedAt ?? t;
  const w: Workout = {
    id: newId(),
    programId: s.programId,
    dayId: s.dayId,
    week: s.week,
    startedAt: s.startedAt,
    endedAt: end,
    activeMs: activeMs(s, end),
    createdAt: t,
    updatedAt: t,
  };
  await db.workouts.add(w);
  await save(undefined);
  return w;
}

/**
 * "end workout": sets not logged yet are skipped, and the workout is saved. Logging the last set
 * doesn't end it: there may be another set or exercise to add.
 */
export async function finishWorkout(t = now()): Promise<Workout | undefined> {
  return tx(async () => {
    const s = await currentSession();
    if (!s) return undefined;
    await finishDay(s.programId, s.dayId, s.week);
    return complete(s, t);
  });
}

/**
 * Drops the workout: sets logged since it started are cleared, exercises added just for it go
 * (and notes first written in it), and no workout is saved.
 */
export async function discardWorkout(t = now()): Promise<void> {
  await tx(async () => {
    const s = await currentSession();
    if (!s) return;
    const exercises = await db.exercises.where('dayId').equals(s.dayId).toArray();
    const exIds = new Set(exercises.map((e) => e.id));
    for (const e of exercises) {
      const oneOff = e.activeFromWeek === s.week && e.activeUntilWeek === s.week && e.createdAt >= s.startedAt;
      if (oneOff && e.deletedAt === undefined) await db.exercises.update(e.id, { deletedAt: t, updatedAt: t });
    }
    const logs = await db.setLogs.where('programId').equals(s.programId).toArray();
    for (const l of logs) {
      if (l.deletedAt === undefined && l.week === s.week && exIds.has(l.exerciseId) && l.createdAt >= s.startedAt) {
        await db.setLogs.update(l.id, { deletedAt: t, updatedAt: t });
      }
    }
    // Notes first written during it go too; one written before keeps its latest text.
    const notes = await db.exerciseNotes.where('programId').equals(s.programId).toArray();
    for (const n of notes) {
      if (n.deletedAt === undefined && n.week === s.week && exIds.has(n.exerciseId) && n.createdAt >= s.startedAt) {
        await db.exerciseNotes.update(n.id, { deletedAt: t, updatedAt: t });
      }
    }
    await regenerate(s.programId);
    await save(undefined);
  });
}
