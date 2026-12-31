import { useLiveQuery } from 'dexie-react-hooks';
import { earlierNote, exerciseNote, noteReply, setExerciseNote, setNoteReply } from '../db/notes';
import { LIMITS } from '../domain/validate';
import type { Exercise, ExerciseNote, NoteReply } from '../domain/types';
import { useSyncStatus } from '../sync/status';
import { inputCls } from './components/ui';
import { run } from './hooks';
import { ReportProblem } from './Report';
import { withUndo } from './toast';

/*
 * An exercise's two kinds of notes: the trainer's, written with the program (Exercise.notes), and
 * the person training's, written during a workout (one per exercise and week, see db/notes.ts).
 * In a client's space the trainer doesn't write workout notes: they read the client's and reply.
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

/** A trainer looking at one of their client's spaces: they reply to workout notes rather than write them. */
export function useCoaching(): boolean {
  const sp = useSyncStatus().space;
  return sp?.role === 'trainer' && !sp.personal;
}

/** The trainer's reply, shown to the client under their note. */
function CoachLine({ text }: { text: string }) {
  return (
    <>
      <p className="whitespace-pre-wrap text-sm text-dim">coach: {text}</p>
      <ReportProblem />
    </>
  );
}

/**
 * This workout's note on the exercise, saved when the field loses focus, with the note from the
 * last time it was done above it. Read-only shows the note alone (nothing if there's none). Either
 * way the trainer's reply shows under it, and a trainer in a client's space gets the client's note
 * to read and a reply to write instead (see Reply).
 */
export function WorkoutNote({ ex, week, readOnly = false }: { ex: Pick<Exercise, 'id'>; week: number; readOnly?: boolean }) {
  const coaching = useCoaching();
  // [note, reply] so "loaded, none" isn't "loading".
  const loaded = useLiveQuery(async () => [await exerciseNote(ex.id, week), await noteReply(ex.id, week)] as const, [ex.id, week]);
  const earlier = useLiveQuery(() => (readOnly || coaching ? undefined : earlierNote(ex.id, week)), [ex.id, week, readOnly, coaching]);
  if (!loaded) return null;
  const [note, reply] = loaded;
  if (coaching) return <Reply ex={ex} week={week} note={note} reply={reply} />;
  if (readOnly) {
    if (!note) return null;
    return (
      <section aria-label="workout note" className="flex flex-col gap-1 rounded-2xl border border-line p-3">
        <span className={heading}>week {week} workout note</span>
        <p className="whitespace-pre-wrap">{note.text}</p>
        {reply && <CoachLine text={reply.text} />}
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
            {earlier.reply && `\ncoach: ${earlier.reply}`}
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
      {reply && <CoachLine text={reply.text} />}
    </section>
  );
}

/**
 * The trainer's side, in a client's space: the client's note for the week, read-only, and a reply
 * saved when the field loses focus (emptied, it's deleted, with undo). Nothing until the client
 * has written a note, unless a reply is left over from one they deleted.
 */
function Reply({ ex, week, note, reply }: { ex: Pick<Exercise, 'id'>; week: number; note?: ExerciseNote; reply?: NoteReply }) {
  if (!note && !reply) return null;
  const save = (text: string) => {
    if (text.trim() === (reply?.text ?? '')) return;
    run(text.trim() ? setNoteReply(ex.id, week, text) : withUndo('reply deleted', () => setNoteReply(ex.id, week, '')));
  };
  return (
    <section aria-label="workout note" className="flex flex-col gap-1 rounded-2xl border border-line p-3">
      <span className={heading}>week {week} workout note</span>
      <p className="whitespace-pre-wrap">{note ? note.text : <span className="text-dim">deleted by your client</span>}</p>
      <label className="flex flex-col gap-1">
        <span className="text-sm text-dim">your reply</span>
        <textarea
          key={reply?.updatedAt ?? 'none'}
          rows={2}
          maxLength={LIMITS.exerciseNote}
          className={`${inputCls} h-auto py-2`}
          placeholder="answer your client"
          defaultValue={reply?.text ?? ''}
          onBlur={(e) => save(e.target.value)}
        />
      </label>
      <ReportProblem />
    </section>
  );
}
