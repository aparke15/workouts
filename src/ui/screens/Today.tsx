import { useLiveQuery } from 'dexie-react-hooks';
import { db } from '../../db/db';
import { effectiveGoal, hitGoal } from '../../domain/goals';
import { dayHasWork, isDayComplete, nextDay, plansFor } from '../../domain/progress';
import type { Exercise, SetLog, SetPlan } from '../../domain/types';
import { endProgram, type FullProgram } from '../../db/repo';
import { undoable } from '../../db/undo';
import { activeMs, discardWorkout, finishWorkout, startWorkout, type WorkoutSession } from '../../db/workout';
import { useCanEdit } from '../../sync/status';
import { GetStarted } from '../components/Spaces';
import { Button, Empty, Header } from '../components/ui';
import { WorkoutBar, fmtDuration, useWorkoutSession } from '../components/WorkoutBar';
import { cx, fmtGoal } from '../format';
import { run, useActiveProgramId, useProgram } from '../hooks';
import { stopRest, unlockAudio } from '../restTimer';
import { go } from '../router';
import { WeekStrip } from './Calendar';

export function SetDots({ ex, plans, logs }: { ex: Exercise; plans: SetPlan[]; logs: Map<string, SetLog> }) {
  return (
    <div className="flex gap-1.5" aria-hidden>
      {plans.map((p) => {
        const log = logs.get(p.id);
        const cls = !log
          ? 'border-line'
          : !log.done
            ? 'border-neutral-600 bg-neutral-700'
            : hitGoal(ex.metric, effectiveGoal(p), log)
              ? 'border-hit bg-hit'
              : 'border-miss bg-miss';
        return <span key={p.id} className={cx('h-3.5 w-3.5 rounded-full border-2', cls)} />;
      })}
    </div>
  );
}

export function sortedExercisesFor(full: FullProgram, dayId: string, week: number): Exercise[] {
  const withPlans = new Set(plansFor(full, dayId, week).map((p) => p.exerciseId));
  return full.exercises.filter((e) => e.dayId === dayId && withPlans.has(e.id)).sort((a, b) => a.order - b.order);
}

/**
 * Today: pick a workout, look it over, start it. While one is running it takes over this tab
 * (timer, the day's exercises, finish or discard) until it ends.
 */
export function Today({ week: weekParam, dayId: dayParam }: { week?: number; dayId?: string }) {
  const activeId = useActiveProgramId();
  const full = useProgram(activeId);
  const session = useWorkoutSession();
  const canEdit = useCanEdit();
  if (activeId === undefined || full === undefined || session === undefined) return null;
  if (!full) {
    return (
      <>
        <Header title="today" />
        <div className="flex flex-col gap-4 p-4">
          <WeekStrip />
          <NoActive />
        </div>
      </>
    );
  }

  if (session && session.programId === full.program.id) return <WorkoutView full={full} session={session} />;

  if (full.program.endedAt !== undefined) {
    return (
      <>
        <Header title="program finished" sub={full.program.name} />
        <div className="flex flex-col gap-3 p-4">
          <div className="rounded-2xl border border-hit p-4 font-semibold text-hit">{full.program.name} is done. nice work.</div>
          {canEdit && (
            <Button variant="primary" size="lg" onClick={() => go({ name: 'next', programId: full.program.id })}>
              start next program
            </Button>
          )}
          <Button onClick={() => go({ name: 'report', programId: full.program.id })}>see the report</Button>
        </div>
      </>
    );
  }

  const week = weekParam && weekParam >= 1 && weekParam <= full.program.weeks ? weekParam : full.currentWeek;
  const day = dayParam ? full.days.find((d) => d.id === dayParam) : undefined;
  if (day) return <Preview full={full} dayId={day.id} week={week} />;
  return <Picker full={full} week={week} pinned={weekParam !== undefined} />;
}

/** No active program: start one, or pick one from the programs screen if there are any. */
function NoActive() {
  const any = useLiveQuery(async () => (await db.programs.filter((p) => p.deletedAt === undefined && !p.isTemplate).count()) > 0, []);
  if (any === undefined) return null;
  if (!any) return <GetStarted />;
  return (
    <Empty>
      no active program.
      <div className="mt-4">
        <Button variant="primary" onClick={() => go({ name: 'programs' })}>
          pick a program
        </Button>
      </div>
    </Empty>
  );
}

/** Choose today's workout. The next unfinished day is suggested. */
function Picker({ full, week, pinned }: { full: FullProgram; week: number; pinned: boolean }) {
  const canEdit = useCanEdit();
  const days = [...full.days].sort((a, b) => a.order - b.order).filter((d) => dayHasWork(full, d.id, week) || d.notes);
  const suggested = nextDay(full, week);
  const allDone = suggested === null;
  return (
    <>
      <Header
        title="today"
        sub={`${full.program.name} · week ${week} of ${full.program.weeks}`}
        right={
          <div className="flex gap-1">
            <Button size="sm" variant="ghost" label="previous week" disabled={week <= 1} onClick={() => go({ name: 'today', week: week - 1 })}>
              ‹ wk
            </Button>
            <Button size="sm" variant="ghost" label="next week" disabled={week >= full.program.weeks} onClick={() => go({ name: 'today', week: week + 1 })}>
              wk ›
            </Button>
          </div>
        }
      />
      <main className="flex flex-col gap-4 p-4">
        <WeekStrip />
        {allDone && !pinned && <div className="rounded-2xl border border-hit p-4 font-semibold text-hit">week {week} done. nice.</div>}
        {canEdit && allDone && !pinned && week === full.program.weeks && (
          <Button variant="primary" size="lg" onClick={() => run(endProgram(full.program.id).then(() => go({ name: 'report', programId: full.program.id })))}>
            end program &amp; see the report
          </Button>
        )}
        <section className="flex flex-col gap-2">
          <div className="text-sm font-semibold uppercase tracking-wide text-dim">choose a workout</div>
          {days.map((d) => {
            const done = dayHasWork(full, d.id, week) && isDayComplete(full, d.id, week);
            const count = sortedExercisesFor(full, d.id, week).length;
            return (
              <button
                key={d.id}
                type="button"
                onClick={() => go({ name: 'today', week, dayId: d.id })}
                className={cx(
                  'flex items-center gap-3 rounded-2xl border bg-panel p-4 text-left active:bg-raised',
                  d.id === suggested?.id ? 'border-ink' : 'border-line',
                  done && 'opacity-60',
                )}
              >
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-xl font-bold">{d.name}</span>
                  <span className="text-sm text-dim">
                    {d.type} · {count} exercise{count === 1 ? '' : 's'}
                  </span>
                </span>
                {done ? <span className="font-semibold text-hit">✓ done</span> : d.id === suggested?.id && <span className="text-sm font-semibold">up next</span>}
                <span className="text-2xl text-dim">›</span>
              </button>
            );
          })}
        </section>
      </main>
    </>
  );
}

/** The chosen workout, before starting it. */
function Preview({ full, dayId, week }: { full: FullProgram; dayId: string; week: number }) {
  const day = full.days.find((d) => d.id === dayId);
  const logs = new Map(full.logs.map((l) => [l.setPlanId, l]));
  const done = dayHasWork(full, dayId, week) && isDayComplete(full, dayId, week);
  return (
    <>
      <Header title={day?.name ?? 'workout'} sub={`${full.program.name} · week ${week} of ${full.program.weeks}`} back={{ name: 'today', week }} />
      <main className="flex flex-col gap-3 p-4">
        {done && <div className="rounded-2xl border border-hit p-3 font-semibold text-hit">already done this week.</div>}
        {dayHasWork(full, dayId, week) && (
          <Button
            variant="primary"
            size="lg"
            onClick={() => {
              unlockAudio();
              run(startWorkout(full.program.id, dayId, week).then(() => go({ name: 'today' }, true)));
            }}
          >
            ▶ start workout
          </Button>
        )}
        <Button variant="ghost" onClick={() => go({ name: 'today', week }, true)}>
          choose another workout
        </Button>
        <ExerciseList full={full} dayId={dayId} week={week} logs={logs} />
      </main>
    </>
  );
}

/** A workout in progress. */
function WorkoutView({ full, session }: { full: FullProgram; session: WorkoutSession }) {
  const day = full.days.find((d) => d.id === session.dayId);
  const logs = new Map(full.logs.map((l) => [l.setPlanId, l]));
  const paused = session.pausedAt !== undefined;
  const complete = isDayComplete(full, session.dayId, session.week);
  const finish = () =>
    run(
      undoable(`workout done · ${fmtDuration(activeMs(session))}`, async () => {
        await finishWorkout();
        stopRest();
      }),
    );
  return (
    <>
      <Header title={day?.name ?? 'workout'} sub={`${full.program.name} · week ${session.week}`} below={<WorkoutBar session={session} />} />
      <main className="flex flex-col gap-3 p-4">
        {paused && <div className="rounded-2xl border border-miss p-3 text-center font-semibold text-miss">paused. resume to keep logging.</div>}
        <ExerciseList
          full={full}
          dayId={session.dayId}
          week={session.week}
          logs={logs}
          onOpen={paused ? undefined : (ex) => go({ name: 'log', exerciseId: ex.id, week: session.week })}
        />
        <Button variant="primary" size="lg" onClick={finish}>
          {complete ? 'finish workout' : 'finish workout (skip remaining sets)'}
        </Button>
        <Button
          variant="ghost"
          onClick={() =>
            run(
              undoable('workout discarded', async () => {
                await discardWorkout();
                stopRest();
              }),
            )
          }
        >
          discard workout
        </Button>
      </main>
    </>
  );
}

function ExerciseList({ full, dayId, week, logs, onOpen }: { full: FullProgram; dayId: string; week: number; logs: Map<string, SetLog>; onOpen?: (ex: Exercise) => void }) {
  const canEdit = useCanEdit();
  const exercises = sortedExercisesFor(full, dayId, week);
  const day = full.days.find((d) => d.id === dayId);
  if (exercises.length === 0) {
    return (
      <Empty>
        {day?.notes || 'nothing planned for this day.'}
        {canEdit && (
          <div className="mt-4">
            <Button onClick={() => go({ name: 'editDay', programId: full.program.id, dayId })}>edit day</Button>
          </div>
        )}
      </Empty>
    );
  }
  return (
    <ul className="flex flex-col gap-3">
      {exercises.map((ex) => {
        const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week).sort((a, b) => a.setNumber - b.setNumber);
        const next = plans.find((p) => !logs.has(p.id));
        const goal = next ?? plans[0];
        const body = (
          <>
            <div className="min-w-0 flex-1">
              <div className="truncate text-xl font-bold">{ex.name}</div>
              <div className="mt-1 text-dim">
                {plans.length} × {goal ? fmtGoal(ex, effectiveGoal(goal)) : '—'}
                {goal?.override && <span className="ml-2 text-miss">●</span>}
              </div>
              <div className="mt-3">
                <SetDots ex={ex} plans={plans} logs={logs} />
              </div>
            </div>
            {onOpen && <span className="text-3xl text-dim">›</span>}
          </>
        );
        const cls = cx('flex w-full items-center gap-3 rounded-2xl border bg-panel p-4 text-left', next ? 'border-line' : 'border-neutral-800 opacity-70');
        return (
          <li key={ex.id}>
            {onOpen ? (
              <button type="button" onClick={() => onOpen(ex)} className={cx(cls, 'active:bg-raised')}>
                {body}
              </button>
            ) : (
              <div className={cls}>{body}</div>
            )}
          </li>
        );
      })}
    </ul>
  );
}
