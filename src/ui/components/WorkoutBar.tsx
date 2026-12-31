import { useLiveQuery } from 'dexie-react-hooks';
import { useEffect, useState } from 'react';
import { db } from '../../db/db';
import { activeMs, currentSession, pauseWorkout, resumeWorkout, SESSION_KEY, type WorkoutSession } from '../../db/workout';
import { clock, pauseRest, resumeRest } from '../restTimer';
import { run } from '../hooks';
import { cx } from '../format';

/** The workout in progress on this phone: undefined while loading, null when there is none. */
export function useWorkoutSession(): WorkoutSession | null | undefined {
  return useLiveQuery(async () => {
    await db.settings.get(SESSION_KEY); // re-run when it changes
    return (await currentSession()) ?? null;
  }, []);
}

export const fmtDuration = (ms: number): string => {
  const secs = Math.floor(ms / 1000);
  const h = Math.floor(secs / 3600);
  return h > 0 ? `${h}:${clock(secs % 3600).padStart(5, '0')}` : clock(secs);
};

/** Workout stopwatch with pause. Pausing stops the rest timer too. */
export function WorkoutBar({ session }: { session: WorkoutSession }) {
  const [, tick] = useState(0);
  const paused = session.pausedAt !== undefined;
  useEffect(() => {
    if (paused) return;
    const id = setInterval(() => tick((n) => n + 1), 500);
    return () => clearInterval(id);
  }, [paused]);
  return (
    <div className={cx('flex items-center gap-3 border-b px-4 py-2 narrow:flex-wrap', paused ? 'border-miss bg-miss/10' : 'border-line bg-panel')} role="timer" aria-label="workout timer">
      <div className="flex-1">
        <div className="text-xs font-semibold uppercase tracking-wide text-dim">{paused ? 'workout paused' : 'workout'}</div>
        <div className="text-2xl font-bold tabular-nums">{fmtDuration(activeMs(session))}</div>
      </div>
      <button
        type="button"
        className="h-11 rounded-xl border border-line px-4 font-bold active:bg-raised"
        onClick={() => {
          if (paused) {
            resumeRest();
            run(resumeWorkout());
          } else {
            pauseRest();
            run(pauseWorkout());
          }
        }}
      >
        {paused ? '▶ resume' : '❚❚ pause'}
      </button>
    </div>
  );
}
