import { useState } from 'react';
import { effectiveGoal, hitGoal } from '../../domain/goals';
import { dayHasWork, isDayComplete, nextDay, plansFor } from '../../domain/progress';
import type { Exercise, SetLog, SetPlan } from '../../domain/types';
import { addCycles, addExercise, endProgram, type FullProgram, type ProgramEntry } from '../../db/repo';
import { isProgramComplete } from '../../domain/programState';
import { undoable } from '../../db/undo';
import { activeMs, discardWorkout, finishWorkout, startWorkout, type WorkoutSession } from '../../db/workout';
import { spaceLabel, useCanEdit, useSyncStatus } from '../../sync/status';
import { SpacesSheet } from '../components/Spaces';
import { SyncBadge } from '../components/SyncBadge';
import { Accordion, BottomSheet, Button, Empty, Header } from '../components/ui';
import { WorkoutBar, fmtDuration, useWorkoutSession } from '../components/WorkoutBar';
import { cx, fmtGoal } from '../format';
import { run, useActiveProgramId, usePrograms, useProgram } from '../hooks';
import { stopRest, unlockAudio } from '../restTimer';
import { go } from '../router';
import { WeekStrip } from './Calendar';
import { ExerciseForm, blankExercise } from './ExerciseForm';
import { AddProgram, ProgramGroup, ProgramSheet, groupPrograms } from './Programs';
import { showToast } from '../toast';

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
 * The workout tab. The current program folds open to its weeks and workouts; up next, inactive
 * and past programs fold open to theirs. Pick a workout, look it over, start it. While one is running it takes
 * over this tab (timer, the day's exercises, add more, end or discard) until it's ended.
 */
export function Today({ week: weekParam, dayId: dayParam }: { week?: number; dayId?: string }) {
  const activeId = useActiveProgramId();
  const full = useProgram(activeId);
  const session = useWorkoutSession();
  const entries = usePrograms();
  if (activeId === undefined || full === undefined || session === undefined || entries === undefined) return null;
  const groups = groupPrograms(entries, activeId);
  const names = new Map(entries.map((e) => [e.program.id, e.program.name]));
  const others = groups.next.length + groups.inactive.length + groups.past.length;

  if (full && session && session.programId === full.program.id) return <WorkoutView full={full} session={session} />;

  const week = full ? (weekParam && weekParam >= 1 && weekParam <= full.program.weeks ? weekParam : full.currentWeek) : 1;
  const day = full && dayParam ? full.days.find((d) => d.id === dayParam) : undefined;
  if (full && day && full.program.endedAt === undefined) return <Preview full={full} dayId={day.id} week={week} />;

  return (
    <>
      <Header title="workout" sub={<SpaceChip />} right={<SyncBadge />} />
      <main className="flex flex-col gap-5 p-4">
        <WeekStrip />
        {full ? (
          <CurrentProgram full={full} week={week} pinned={weekParam !== undefined} next={groups.next.find((e) => e.after === full.program.id)} />
        ) : (
          <NoCurrent hasOthers={others > 0} justEnded={groups.next.length === 0 ? groups.past[0] : undefined} />
        )}
        <ProgramGroup title="queued" entries={groups.next} names={names} />
        <ProgramGroup title="inactive" entries={groups.inactive} names={names} />
        <ProgramGroup title="past programs" entries={groups.past} names={names} />
        {(full || others > 0) && <AddProgram />}
      </main>
    </>
  );
}

/** Which space this is (yours, a client's, your trainer's), with a way to switch. */
function SpaceChip() {
  const s = useSyncStatus();
  const [open, setOpen] = useState(false);
  if (!s.email || !s.space) return null;
  return (
    <>
      <button type="button" className="text-sm text-dim" aria-label={`showing ${spaceLabel(s.space)}. switch`} onClick={() => setOpen(true)}>
        {spaceLabel(s.space)} ⌄
      </button>
      <SpacesSheet open={open} onClose={() => setOpen(false)} />
    </>
  );
}

/** No current program: the one that just ended, start one, or pick one from the lists below. */
function NoCurrent({ hasOthers, justEnded }: { hasOthers: boolean; justEnded?: ProgramEntry }) {
  const canEdit = useCanEdit();
  // Ended in the last two weeks, with nothing queued after it: offer what comes next.
  if (justEnded?.endedAt && Date.now() - justEnded.endedAt < 14 * 86400_000) {
    return (
      <section className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
        <div className="truncate text-xl font-bold">{justEnded.program.name}</div>
        <div className="font-semibold text-hit">{justEnded.program.name} is done. nice work.</div>
        {canEdit ? (
          <Button variant="primary" size="lg" onClick={() => go({ name: 'next', programId: justEnded.program.id })}>
            start next program
          </Button>
        ) : (
          <div className="text-sm text-dim">your trainer sets up what comes next.</div>
        )}
        <Button size="sm" onClick={() => go({ name: 'report', programId: justEnded.program.id })}>
          report
        </Button>
      </section>
    );
  }
  if (hasOthers) return <Empty>no current program. open one below and make it current, or start a new one.</Empty>;
  if (!canEdit) return <Empty>your trainer hasn't added a program yet. it shows up here when they do.</Empty>;
  return (
    <section className="flex flex-col gap-3 rounded-2xl border border-dashed border-line p-6 text-center">
      <div className="text-lg font-bold">no programs yet</div>
      <div className="text-dim">create one (from scratch or a template), import a file, or join a trainer.</div>
      <Button variant="primary" size="lg" onClick={() => go({ name: 'new' })}>
        create a program
      </Button>
      <AddProgram compact />
    </section>
  );
}

/** "current program": its weeks, and that week's workouts to choose from. The next unfinished one is suggested. */
function CurrentProgram({ full, week, pinned, next }: { full: FullProgram; week: number; pinned: boolean; next?: ProgramEntry }) {
  const [options, setOptions] = useState(false);
  const p = full.program;
  const days = [...full.days].sort((a, b) => a.order - b.order).filter((d) => dayHasWork(full, d.id, week) || d.notes);
  const suggested = nextDay(full, week);
  const allDone = suggested === null;
  const ended = p.endedAt !== undefined;
  return (
    <Accordion title="current program" defaultOpen>
      <div className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
        <div className="flex items-start gap-3">
          <div className="min-w-0 flex-1">
            <div className="truncate text-xl font-bold">{p.name}</div>
            <div className="text-sm text-dim">{ended ? `finished ${new Date(p.endedAt ?? 0).toLocaleDateString()}` : `on week ${full.currentWeek} of ${p.weeks}`}</div>
          </div>
          <Button size="sm" variant="ghost" label="program options" onClick={() => setOptions(true)}>
            ⋯
          </Button>
        </div>

        {!ended && (
          <>
            <WeekPills full={full} week={week} />
            {allDone && !pinned && week !== p.weeks && <div className="font-semibold text-hit">week {week} done. nice.</div>}
            {!pinned && isProgramComplete(full) && <Finished full={full} next={next} />}
            <ul className="flex flex-col gap-2" aria-label={`week ${week} workouts`}>
              {days.map((d) => {
                const done = dayHasWork(full, d.id, week) && isDayComplete(full, d.id, week);
                const count = sortedExercisesFor(full, d.id, week).length;
                return (
                  <li key={d.id}>
                    <button
                      type="button"
                      onClick={() => go({ name: 'today', week, dayId: d.id })}
                      className={cx('flex w-full items-center gap-3 rounded-xl border bg-black/30 p-3 text-left active:bg-raised', d.id === suggested?.id ? 'border-ink' : 'border-line', done && 'opacity-60')}
                    >
                      <span className="min-w-0 flex-1">
                        <span className="block truncate text-lg font-bold">{d.name}</span>
                        <span className="text-sm text-dim">
                          {d.type} · {count} exercise{count === 1 ? '' : 's'}
                        </span>
                      </span>
                      {done ? <span className="font-semibold text-hit">✓ done</span> : d.id === suggested?.id && <span className="text-sm font-semibold">up next</span>}
                      <span className="text-2xl text-dim">›</span>
                    </button>
                  </li>
                );
              })}
            </ul>
          </>
        )}
        <Button size="sm" onClick={() => go({ name: 'report', programId: p.id })}>
          report
        </Button>
      </div>
      <ProgramSheet program={options ? p : undefined} onClose={() => setOptions(false)} />
    </Accordion>
  );
}

/** Every workout of the last week is logged: end the program (whatever's queued starts) or go round again. */
function Finished({ full, next }: { full: FullProgram; next?: ProgramEntry }) {
  const p = full.program;
  const cycle = p.cycleWeeks ?? p.weeks;
  const [cycles, setCycles] = useState(1);
  const room = Math.floor((104 - p.weeks) / cycle);
  const end = async () => {
    const started = await endProgram(p.id);
    if (started) showToast(`${p.name} ended. ${next?.program.name ?? 'the next program'} starts now.`);
    else go({ name: 'report', programId: p.id });
  };
  const more = async () => {
    await addCycles(p.id, cycles);
    showToast(`${cycles * cycle} weeks added`);
  };
  return (
    <section aria-label="program finished" className="flex flex-col gap-3 rounded-xl border border-hit/40 p-3">
      <div className="font-semibold text-hit">all {p.weeks} weeks done. nice work.</div>
      <Button variant="primary" size="lg" onClick={() => run(end())}>
        {next ? `end it and start ${next.program.name}` : 'end program & see the report'}
      </Button>
      {room >= 1 && (
        <div className="flex items-center gap-2">
          <button type="button" aria-label="fewer cycles" disabled={cycles <= 1} onClick={() => setCycles(cycles - 1)} className="h-12 w-12 shrink-0 rounded-xl border border-line bg-raised text-2xl font-bold disabled:opacity-30">
            −
          </button>
          <Button className="flex-1" onClick={() => run(more())}>
            {`add ${cycles === 1 ? 'a cycle' : `${cycles} cycles`} (+${cycles * cycle} weeks)`}
          </Button>
          <button type="button" aria-label="more cycles" disabled={cycles >= room} onClick={() => setCycles(cycles + 1)} className="h-12 w-12 shrink-0 rounded-xl border border-line bg-raised text-2xl font-bold disabled:opacity-30">
            +
          </button>
        </div>
      )}
    </section>
  );
}

/** Every week of the program; tap one to see its workouts. They wrap rather than scroll. */
function WeekPills({ full, week }: { full: FullProgram; week: number }) {
  const weeks = Array.from({ length: full.program.weeks }, (_, i) => i + 1);
  return (
    <div role="group" aria-label="weeks" className="flex flex-wrap gap-1.5">
      {weeks.map((w) => {
        const done = full.days.some((d) => dayHasWork(full, d.id, w)) && full.days.every((d) => isDayComplete(full, d.id, w));
        return (
          <button
            key={w}
            type="button"
            aria-pressed={w === week}
            aria-label={`week ${w}${w === full.currentWeek ? ' (this week)' : ''}${done ? ', done' : ''}`}
            onClick={() => go(w === full.currentWeek ? { name: 'today' } : { name: 'today', week: w }, true)}
            className={cx(
              'flex h-10 min-w-10 items-center justify-center rounded-full border px-3 text-sm font-semibold',
              w === week ? 'border-ink bg-ink text-black' : done ? 'border-hit text-hit' : 'border-line text-ink',
              w === full.currentWeek && w !== week && 'border-ink',
            )}
          >
            {w === full.currentWeek ? `wk ${w}` : w}
          </button>
        );
      })}
    </div>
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
        <DayNotes full={full} dayId={dayId} week={week} />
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

/** A workout in progress. It stays open until it's ended, so sets and exercises can be added after the plan is done. */
function WorkoutView({ full, session }: { full: FullProgram; session: WorkoutSession }) {
  const [adding, setAdding] = useState(false);
  const day = full.days.find((d) => d.id === session.dayId);
  const logs = new Map(full.logs.map((l) => [l.setPlanId, l]));
  const paused = session.pausedAt !== undefined;
  const complete = isDayComplete(full, session.dayId, session.week);
  const end = () =>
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
        <DayNotes full={full} dayId={session.dayId} week={session.week} />
        {complete && !paused && <div className="rounded-2xl border border-hit p-3 text-center font-semibold text-hit">every set logged. add more, or end the workout.</div>}
        <ExerciseList
          full={full}
          dayId={session.dayId}
          week={session.week}
          logs={logs}
          onOpen={paused ? undefined : (ex) => go({ name: 'log', exerciseId: ex.id, week: session.week })}
        />
        <Button disabled={paused} onClick={() => setAdding(true)}>
          + add exercise
        </Button>
        <Button variant={complete ? 'hit' : 'primary'} size="lg" onClick={end}>
          end workout
        </Button>
        {!complete && <div className="-mt-2 text-center text-sm text-dim">sets you haven't logged are marked skipped.</div>}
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
      {adding && <AddExerciseSheet dayId={session.dayId} week={session.week} onClose={() => setAdding(false)} />}
    </>
  );
}

/** Adds an exercise to the workout in progress: just this once, or to this workout every week from now on. */
function AddExerciseSheet({ dayId, week, onClose }: { dayId: string; week: number; onClose: () => void }) {
  const [keep, setKeep] = useState(false);
  return (
    <BottomSheet open onClose={onClose} title="add exercise">
      <label className="flex items-center gap-3 rounded-xl border border-line p-3">
        <input type="checkbox" className="h-5 w-5" checked={keep} onChange={(e) => setKeep(e.target.checked)} />
        <span>
          <span className="block font-semibold">keep it in this workout</span>
          <span className="text-sm text-dim">{keep ? 'added to this workout from this week on.' : 'just this time.'}</span>
        </span>
      </label>
      <ExerciseForm
        initial={{ ...blankExercise(), defaultSets: 3 }}
        submitLabel="add to workout"
          offerShare
        onSubmit={(v) =>
          run(
            addExercise(dayId, v, keep ? { from: week } : { from: week, until: week }).then((id) => {
              onClose();
              go({ name: 'log', exerciseId: id, week });
            }),
          )
        }
      />
    </BottomSheet>
  );
}

/** A day's notes (e.g. how a circuit runs). Days without exercises show them in the list instead. */
function DayNotes({ full, dayId, week }: { full: FullProgram; dayId: string; week: number }) {
  const notes = full.days.find((d) => d.id === dayId)?.notes?.trim();
  if (!notes || sortedExercisesFor(full, dayId, week).length === 0) return null;
  return <p className="whitespace-pre-wrap rounded-2xl border border-line p-3 text-dim">{notes}</p>;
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
