import { useLiveQuery } from 'dexie-react-hooks';
import { earlierNote, exerciseNote, setExerciseNote } from '../db/notes';
import { LIMITS } from '../domain/validate';
import type { Exercise } from '../domain/types';
import { inputCls } from './components/ui';
import { run } from './hooks';

/*
 * An exercise's two kinds of notes: the trainer's, written with the program (Exercise.notes), and
 * the person training's, written during a workout (one per exercise and week, see db/notes.ts).
 */

const heading = 'text-sm font-semibold uppercase tracking-wide text-dim';

/** The trainer's notes on how to do the exercise. Nothing when there are none. */
export function ExerciseNotes({ ex }: { ex: Pick<Exercise, 'notes'> }) {
  const notes = ex.notes?.trim();
  if (!notes) return null;
  return (
    <section aria-label="exercise notes" className="flex flex-col gap-1 rounded-2xl border border-line p-3">
      <span className={heading}>exercise notes</span>
      <p className="whitespace-pre-wrap">{notes}</p>
    </section>
  );
}

const fmtDay = (at: number) => new Date(at).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });

/**
 * This workout's note on the exercise, saved when the field loses focus, with the note from the
 * last time it was done above it. Read-only shows the note alone (nothing if there's none).
 */
export function WorkoutNote({ ex, week, readOnly = false }: { ex: Pick<Exercise, 'id'>; week: number; readOnly?: boolean }) {
  // [note] so "loaded, none" isn't "loading".
  const loaded = useLiveQuery(async () => [await exerciseNote(ex.id, week)] as const, [ex.id, week]);
  const earlier = useLiveQuery(() => (readOnly ? undefined : earlierNote(ex.id, week)), [ex.id, week, readOnly]);
  if (!loaded) return null;
  const [note] = loaded;
  if (readOnly) {
    if (!note) return null;
    return (
      <section aria-label="workout note" className="flex flex-col gap-1 rounded-2xl border border-line p-3">
        <span className={heading}>week {week} workout note</span>
        <p className="whitespace-pre-wrap">{note.text}</p>
      </section>
    );
  }
  return (
    <section className="flex flex-col gap-1">
      <label className="flex flex-col gap-1">
        <span className={heading}>workout notes</span>
        {earlier && (
          <span className="whitespace-pre-wrap text-sm text-dim">
            last time ({earlier.programName ? `${earlier.programName}, ` : ''}week {earlier.week}, {fmtDay(earlier.at)}): {earlier.text}
          </span>
        )}
        <textarea
          // Remount when the note changes elsewhere (another phone), so the field shows it.
          key={note?.updatedAt ?? 'none'}
          rows={2}
          maxLength={LIMITS.exerciseNote}
          className={`${inputCls} h-auto py-2`}
          placeholder="how it went: form, pain, what to change next time"
          defaultValue={note?.text ?? ''}
          onBlur={(e) => e.target.value.trim() !== (note?.text ?? '') && run(setExerciseNote(ex.id, week, e.target.value))}
        />
      </label>
    </section>
  );
}
