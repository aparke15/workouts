import { historyKey } from '../domain/library';
import { exerciseNoteIdFor, noteReplyIdFor } from '../domain/ids';
import { LIMITS } from '../domain/validate';
import type { ExerciseNote, ID, NoteReply } from '../domain/types';
import { db, now } from './db';
import { tx } from './repo';

/*
 * Workout notes: what the person training writes about an exercise during one workout (one week
 * of it). The trainer's notes on an exercise live on the exercise itself (Exercise.notes). In a
 * client's space the client writes the workout notes and the trainer answers each with a note
 * reply (one per exercise and week too); the server refuses a trainer's workout note there.
 */

/** The note written for this exercise in this week, if there is one. */
export async function exerciseNote(exerciseId: ID, week: number): Promise<ExerciseNote | undefined> {
  const n = await db.exerciseNotes.get(exerciseNoteIdFor(exerciseId, week));
  return n && n.deletedAt === undefined ? n : undefined;
}

/** Writes this week's note on an exercise. Blank deletes it. */
export async function setExerciseNote(exerciseId: ID, week: number, text: string, t = now()): Promise<void> {
  const trimmed = text.trim().slice(0, LIMITS.exerciseNote);
  await tx(async () => {
    const ex = await db.exercises.get(exerciseId);
    if (!ex) throw new Error('exercise not found');
    const id = exerciseNoteIdFor(exerciseId, week);
    const cur = await db.exerciseNotes.get(id);
    const live = cur !== undefined && cur.deletedAt === undefined;
    if (!trimmed) {
      if (live) await db.exerciseNotes.update(id, { text: '', deletedAt: t, updatedAt: t });
      return;
    }
    if (live && cur.text === trimmed) return;
    // A note written again after being cleared counts as new (see discardWorkout).
    await db.exerciseNotes.put({ id, programId: ex.programId, exerciseId, week, text: trimmed, createdAt: live ? cur.createdAt : t, updatedAt: t });
  });
}

/** The trainer's reply to this week's note on the exercise, if there is one. */
export async function noteReply(exerciseId: ID, week: number): Promise<NoteReply | undefined> {
  const r = await db.noteReplies.get(noteReplyIdFor(exerciseId, week));
  return r && r.deletedAt === undefined ? r : undefined;
}

/** Writes the trainer's reply to this week's note on an exercise. Blank deletes it. */
export async function setNoteReply(exerciseId: ID, week: number, text: string, t = now()): Promise<void> {
  const trimmed = text.trim().slice(0, LIMITS.exerciseNote);
  await tx(async () => {
    const ex = await db.exercises.get(exerciseId);
    if (!ex) throw new Error('exercise not found');
    const id = noteReplyIdFor(exerciseId, week);
    const cur = await db.noteReplies.get(id);
    const live = cur !== undefined && cur.deletedAt === undefined;
    if (!trimmed) {
      if (live) await db.noteReplies.update(id, { text: '', deletedAt: t, updatedAt: t });
      return;
    }
    if (live && cur.text === trimmed) return;
    await db.noteReplies.put({ id, programId: ex.programId, exerciseId, week, text: trimmed, createdAt: live ? cur.createdAt : t, updatedAt: t });
  });
}

export interface EarlierNote {
  text: string;
  week: number;
  /** When it was last written. */
  at: number;
  /** Set when it's from another program. */
  programName?: string;
  /** The trainer's reply to it, if any. */
  reply?: string;
}

/**
 * The note from the last time this exercise was done: an earlier week of the same exercise, or
 * the same exercise (by history key, like the progress screens) in another program. A deleted
 * program's notes are left out, like the rest of its training.
 */
export async function earlierNote(exerciseId: ID, week: number): Promise<EarlierNote | undefined> {
  const ex = await db.exercises.get(exerciseId);
  if (!ex) return undefined;
  const key = historyKey(ex.name, ex.metric);
  // No index on names, so every exercise is read (as recordsBefore does).
  const same = (await db.exercises.toArray()).filter((e) => typeof e.name === 'string' && historyKey(e.name, e.metric) === key);
  const notes = (await db.exerciseNotes.where('exerciseId').anyOf(same.map((e) => e.id)).toArray()).filter(
    (n) => n.deletedAt === undefined && n.text.trim() !== '' && !(n.exerciseId === exerciseId && n.week >= week),
  );
  if (notes.length === 0) return undefined;
  const programs = new Map((await db.programs.bulkGet([...new Set(notes.map((n) => n.programId))])).filter((p) => p !== undefined).map((p) => [p.id, p]));
  const last = notes
    .filter((n) => programs.get(n.programId)?.deletedAt === undefined && programs.has(n.programId))
    .sort((a, b) => b.updatedAt - a.updatedAt || b.week - a.week)[0];
  if (!last) return undefined;
  const reply = await noteReply(last.exerciseId, last.week);
  return {
    text: last.text,
    week: last.week,
    at: last.updatedAt,
    programName: last.programId === ex.programId ? undefined : programs.get(last.programId)?.name,
    reply: reply?.text,
  };
}
