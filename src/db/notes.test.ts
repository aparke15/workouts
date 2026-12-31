import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { db } from './db';
import { copyProgram, deleteProgram, loadProgram, restoreProgram, updateExercise, type ExerciseInput, type FullProgram } from './repo';
import { swap } from './swap';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';
import { earlierNote, exerciseNote, noteReply, setExerciseNote, setNoteReply } from './notes';
import { undoable } from './undo';
import { currentSession, discardWorkout, startWorkout } from './workout';
import { exportProgram, importProgram, parseExport } from './io';

let pid = '';
let full: FullProgram;
const exNamed = (f: FullProgram, name: string) => f.exercises.find((e) => e.name === name)!;
const inputOf = ({ name, metric, repRange, defaultSets, startWeight, progression, restSeconds, notes }: ExerciseInput): ExerciseInput => ({
  name,
  metric,
  repRange,
  defaultSets,
  startWeight,
  progression,
  restSeconds,
  notes,
});

beforeEach(async () => {
  await db.delete();
  await db.open();
  pid = await createFromTemplate(TEST_TEMPLATE, 'p');
  full = (await loadProgram(pid))!;
});

describe("the trainer's exercise notes", () => {
  it('are saved with the exercise, and left behind by a swap', async () => {
    const press = exNamed(full, 'overhead press');
    await updateExercise(press.id, { ...inputOf(press), notes: 'ribs down, squeeze glutes' });
    expect((await db.exercises.get(press.id))!.notes).toBe('ribs down, squeeze glutes');

    // Cues for one exercise don't apply to its replacement.
    const nid = await swap(press.id, 'push press');
    expect((await db.exercises.get(nid))!.notes).toBeUndefined();
  });

  it('can be cleared', async () => {
    const press = exNamed(full, 'overhead press');
    await updateExercise(press.id, { ...inputOf(press), notes: 'cue' });
    await updateExercise(press.id, { ...inputOf(press), notes: undefined });
    expect((await db.exercises.get(press.id))!.notes).toBeUndefined();
  });
});

describe('workout notes', () => {
  it('keep one note per exercise and week, trimmed, and blank deletes it', async () => {
    const squat = exNamed(full, 'dumbbell back squat');
    await setExerciseNote(squat.id, 1, '  knees caved on set 3 ', 1_000);
    await setExerciseNote(squat.id, 1, 'knees caved on set 3, go lighter', 2_000);
    expect(await db.exerciseNotes.count()).toBe(1);
    expect(await exerciseNote(squat.id, 1)).toMatchObject({ programId: pid, exerciseId: squat.id, week: 1, text: 'knees caved on set 3, go lighter', createdAt: 1_000, updatedAt: 2_000 });
    expect(await exerciseNote(squat.id, 2)).toBeUndefined();

    await setExerciseNote(squat.id, 1, '   ', 3_000);
    expect(await exerciseNote(squat.id, 1)).toBeUndefined();
    // Kept as a deletion, so the deletion syncs.
    expect((await db.exerciseNotes.toArray())[0]).toMatchObject({ deletedAt: 3_000, text: '' });
  });

  it("show the last time's note: an earlier week, or the same exercise in another program", async () => {
    const squat = exNamed(full, 'dumbbell back squat');
    expect(await earlierNote(squat.id, 2)).toBeUndefined();
    await setExerciseNote(squat.id, 1, 'week 1 felt easy', 1_000);
    await setExerciseNote(squat.id, 2, 'week 2 this week', 2_000);
    expect(await earlierNote(squat.id, 2)).toEqual({ text: 'week 1 felt easy', week: 1, at: 1_000 });
    // Not this week's own note, nor a later week's.
    expect(await earlierNote(squat.id, 1)).toBeUndefined();

    const other = (await loadProgram(await copyProgram(pid, { name: 'block 2', isTemplate: false })))!;
    const squat2 = exNamed(other, 'dumbbell back squat');
    expect(await earlierNote(squat2.id, 1)).toEqual({ text: 'week 2 this week', week: 2, at: 2_000, programName: 'p' });
    // Other exercises' notes don't count.
    expect(await earlierNote(exNamed(other, 'overhead press').id, 1)).toBeUndefined();

    // A deleted program's notes are hidden with the rest of its training, and come back with it.
    await deleteProgram(pid);
    expect(await earlierNote(squat2.id, 1)).toBeUndefined();
    await restoreProgram(pid);
    expect((await earlierNote(squat2.id, 1))?.text).toBe('week 2 this week');
  });

  it('written during a discarded workout go with it; older ones keep their text', async () => {
    const day = full.days.find((d) => d.name === 'strength a')!;
    const squat = exNamed(full, 'dumbbell back squat');
    const press = exNamed(full, 'overhead press');
    await setExerciseNote(press.id, 1, 'written before', 500);
    await startWorkout(pid, day.id, 1, 1_000);
    await setExerciseNote(squat.id, 1, 'written during', 2_000);
    await setExerciseNote(press.id, 1, 'edited during', 2_000);
    await discardWorkout(3_000);
    expect(await exerciseNote(squat.id, 1)).toBeUndefined();
    expect((await exerciseNote(press.id, 1))?.text).toBe('edited during');
  });

  it("stay when a trainer discards a workout in a client's space: they're the client's", async () => {
    const day = full.days.find((d) => d.name === 'strength a')!;
    const squat = exNamed(full, 'dumbbell back squat');
    await startWorkout(pid, day.id, 1, 1_000);
    await setExerciseNote(squat.id, 1, 'from the client', 2_000);
    const before = await db.exerciseNotes.toArray();
    await discardWorkout(3_000, { keepNotes: true });
    expect(await db.exerciseNotes.toArray()).toEqual(before);
    expect(await currentSession()).toBeUndefined();
  });

  it('travel with an exported program', async () => {
    const squat = exNamed(full, 'dumbbell back squat');
    await setExerciseNote(squat.id, 3, 'pause at the bottom', 1_000);
    const file = parseExport(JSON.parse(JSON.stringify(await exportProgram(pid))));
    const imported = (await loadProgram(await importProgram(file)))!;
    expect((await exerciseNote(exNamed(imported, 'dumbbell back squat').id, 3))?.text).toBe('pause at the bottom');

    // Files from before notes still import.
    const { exerciseNotes: _, ...old } = file;
    expect(() => parseExport(JSON.parse(JSON.stringify(old)))).not.toThrow();
  });
});

describe("the trainer's replies to workout notes", () => {
  it('keep one reply per exercise and week, trimmed; blank deletes it, and undo brings it back', async () => {
    const squat = exNamed(full, 'dumbbell back squat');
    await setExerciseNote(squat.id, 1, 'knee hurt on set 3', 1_000);
    await setNoteReply(squat.id, 1, '  go lighter, film it ', 2_000);
    await setNoteReply(squat.id, 1, 'go lighter, film it next time', 3_000);
    expect(await db.noteReplies.count()).toBe(1);
    expect(await noteReply(squat.id, 1)).toMatchObject({ id: `${squat.id}:w1:reply`, programId: pid, week: 1, text: 'go lighter, film it next time', createdAt: 2_000, updatedAt: 3_000 });
    // The client's note is untouched.
    expect((await exerciseNote(squat.id, 1))?.text).toBe('knee hurt on set 3');

    const { undo } = await undoable(() => setNoteReply(squat.id, 1, ' '));
    expect(await noteReply(squat.id, 1)).toBeUndefined();
    expect((await db.noteReplies.toArray())[0]).toMatchObject({ text: '' });
    await undo();
    expect((await noteReply(squat.id, 1))?.text).toBe('go lighter, film it next time');
  });

  it("show in the last time's note", async () => {
    const squat = exNamed(full, 'dumbbell back squat');
    await setExerciseNote(squat.id, 1, 'knee hurt', 1_000);
    expect((await earlierNote(squat.id, 2))?.reply).toBeUndefined();
    await setNoteReply(squat.id, 1, 'go lighter', 2_000);
    expect(await earlierNote(squat.id, 2)).toEqual({ text: 'knee hurt', week: 1, at: 1_000, reply: 'go lighter' });
  });

  it('travel with an exported program', async () => {
    const squat = exNamed(full, 'dumbbell back squat');
    await setExerciseNote(squat.id, 2, 'knee hurt', 1_000);
    await setNoteReply(squat.id, 2, 'go lighter', 2_000);
    const file = parseExport(JSON.parse(JSON.stringify(await exportProgram(pid))));
    const sq = exNamed((await loadProgram(await importProgram(file)))!, 'dumbbell back squat');
    expect((await noteReply(sq.id, 2))?.text).toBe('go lighter');

    // Files from before replies still import.
    const { noteReplies: _, ...old } = file;
    expect(() => parseExport(JSON.parse(JSON.stringify(old)))).not.toThrow();
    // A malformed one is refused.
    expect(() => parseExport({ ...JSON.parse(JSON.stringify(file)), noteReplies: [{ id: 'x' }] })).toThrow(/note reply/);
  });

  it("stay out, notes and all, when a trainer imports the program into a client's space", async () => {
    const squat = exNamed(full, 'dumbbell back squat');
    await setExerciseNote(squat.id, 2, 'knee hurt', 1_000);
    await setNoteReply(squat.id, 2, 'go lighter', 2_000);
    const file = parseExport(JSON.parse(JSON.stringify(await exportProgram(pid))));
    const id = await importProgram(file, { leaveNotes: true });
    expect((await loadProgram(id))!.days).toHaveLength(full.days.length);
    expect(await db.exerciseNotes.where('programId').equals(id).count()).toBe(0);
    expect(await db.noteReplies.where('programId').equals(id).count()).toBe(0);
    // The program they came from keeps its own.
    expect((await exerciseNote(squat.id, 2))?.text).toBe('knee hurt');
  });
});
