import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { now } from '../../db/db';
import { deleteWorkout, finishedWorkout, updateWorkoutTimes } from '../../db/workout';
import type { Workout } from '../../domain/types';
import { fromLocalInput, retime, timesProblem, toLocalInput, type WorkoutTimes } from '../../domain/workoutTimes';
import { Button, Empty, Field, Header, inputCls } from '../components/ui';
import { fmtDuration } from '../components/WorkoutBar';
import { run } from '../hooks';
import { back } from '../router';
import { showToast, withUndo } from '../toast';

/**
 * A finished workout, reached from the calendar: fix when it started and ended (say "end workout"
 * was pressed the next morning) and how long it took, or delete it.
 */
export function EditWorkout({ id }: { id: string }) {
  const found = useLiveQuery(() => finishedWorkout(id), [id]);
  if (found === undefined) return null;
  if (found === null) {
    return (
      <>
        <Header title="workout" back={{ name: 'calendar' }} />
        <main className="p-4">
          <Empty>this workout is gone.</Empty>
        </main>
      </>
    );
  }
  const dayName = found.dayName ?? 'workout';
  return (
    <>
      <Header title={dayName} sub={found.isOneOff ? 'one-off' : `${found.programName ?? ''} · week ${found.workout.week}`} back={{ name: 'calendar' }} />
      {/* Keyed by version, so a change synced in while it's open starts the form over. */}
      <TimesForm key={found.workout.updatedAt} w={found.workout} name={dayName} />
    </>
  );
}

function TimesForm({ w, name }: { w: Workout; name: string }) {
  const [start, setStart] = useState(toLocalInput(w.startedAt));
  const [end, setEnd] = useState(toLocalInput(w.endedAt));
  /** Minutes typed; null until typed, while it follows the start and end. */
  const [minutes, setMinutes] = useState<string | null>(null);

  // Inputs are to the minute. Untouched, the stored times (and their seconds) stay; once either is
  // edited both are taken as shown, so the time between them is what the inputs say.
  const timesEdited = start !== toLocalInput(w.startedAt) || end !== toLocalInput(w.endedAt);
  const change: Partial<WorkoutTimes> = {
    ...(timesEdited ? { startedAt: fromLocalInput(start), endedAt: fromLocalInput(end) } : {}),
    ...(minutes !== null ? { activeMs: minutes.trim() === '' ? NaN : Math.round(Number(minutes) * 60_000) } : {}),
  };
  const times = retime(w, change);
  const problem = timesProblem(times, now());
  const changed = Object.keys(change).length > 0;
  const shown = minutes ?? String(Math.round(times.activeMs / 60_000));

  const save = () =>
    run(
      updateWorkoutTimes(w.id, change).then(() => {
        showToast('workout updated');
        back({ name: 'calendar' });
      }),
    );
  const remove = () =>
    run(
      withUndo(`${name} deleted`, () => deleteWorkout(w.id)).then(() => back({ name: 'calendar' })),
    );

  return (
    <main className="flex flex-col gap-4 p-4">
      <Field label="started">
        <input type="datetime-local" className={inputCls} value={start} onChange={(e) => setStart(e.target.value)} />
      </Field>
      <Field label="ended">
        <input type="datetime-local" className={inputCls} value={end} onChange={(e) => setEnd(e.target.value)} />
      </Field>
      <Field label="time working out (minutes)">
        <input type="number" inputMode="numeric" min={0} className={inputCls} value={shown} onChange={(e) => setMinutes(e.target.value)} />
      </Field>
      <div className="text-sm text-dim">
        {problem ?? (minutes === null && changed ? `start to end: ${fmtDuration(times.activeMs)}. pauses aren't counted, so take them off if there were any.` : `time: ${fmtDuration(times.activeMs)}`)}
      </div>
      <Button variant="primary" size="lg" disabled={!changed || problem !== undefined} onClick={save}>
        save
      </Button>
      <Button variant="ghost" onClick={remove}>
        delete workout
      </Button>
      <div className="-mt-2 text-center text-sm text-dim">it comes off the calendar. the sets you logged stay.</div>
    </main>
  );
}
