import { useState } from 'react';
import { InsteadOf } from '../swap';
import { effectiveGoal, setStatus, type SetStatus } from '../../domain/goals';
import { canUnskip, dayHasDoneSets, dayHasWork, isDayComplete, isDaySkipped, nextDay, sortedExercisesFor } from '../../domain/progress';
import type { Exercise, SetLog, SetPlan } from '../../domain/types';
import { addCycles, addExercise, endProgram, finishDay, unskipDay, type FullProgram, type ProgramEntry } from '../../db/repo';
import { dayTypeLabel, isProgramComplete, lineup, programType } from '../../domain/programState';
import { groupSupersets, supersetLabels, supersetRest } from '../../domain/superset';
import { formatSeconds } from '../../domain/repRange';
import { updateAccountSettings } from '../../db/account';
import { activeMs, discardWorkout, finishWorkout, startWorkout, type WorkoutSession } from '../../db/workout';
import { pastOneOffs, startOneOff } from '../../db/oneOff';
import { isOneOffs } from '../../domain/oneOff';
import { useLiveQuery } from 'dexie-react-hooks';
import { useCanEdit } from '../../sync/status';
import { SpaceChip } from '../components/Spaces';
import { SyncBadge } from '../components/SyncBadge';
import { Accordion, BottomSheet, Button, Empty, Field, Header, Segmented, inputCls } from '../components/ui';
import { WorkoutBar, fmtDuration, useWorkoutSession } from '../components/WorkoutBar';
import { cx, fmtGoal } from '../format';
import { run, useAccountSettings, useActivePrograms, useFullPrograms, usePrograms, useSaysLoading } from '../hooks';
import { SpaceLoadingNote } from '../components/SpaceLoading';
import { stopRest, unlockAudio } from '../restTimer';
import { go } from '../router';
import { WeekStrip } from './Calendar';
import { BackupNudge } from '../components/BackupNudge';
import { QuickLogWeight } from '../components/Body';
import { CheckInCard } from '../checkIn';
import { ExerciseForm, blankExercise } from './ExerciseForm';
import { AddProgram, ProgramGroup, ProgramSheet, RecentlyDeleted, TagFilter, groupPrograms } from '../components/programs';
import { hasTag } from '../../domain/tags';
import { showToast, withUndo } from '../toast';

/** A dot per set. Green and amber are for sets judged against their goal; warm-ups and drop sets are neutral. */
const DOTS: Record<SetStatus, string> = { open: 'border-line', skip: 'border-faint bg-pressed', logged: 'border-dim bg-dim', hit: 'border-hit bg-hit', miss: 'border-miss bg-miss' };

export function SetDots({ ex, plans, logs }: { ex: Exercise; plans: SetPlan[]; logs: Map<string, SetLog> }) {
  return (
    <div className="flex gap-1.5" aria-hidden>
      {plans.map((p) => (
        <span key={p.id} className={cx('h-3.5 w-3.5 rounded-full border-2', DOTS[setStatus(ex.metric, effectiveGoal(p), logs.get(p.id))])} />
      ))}
    </div>
  );
}

/** How the workout tab shows several active programs: an account setting. */
type WorkoutTabView = 'programs' | 'combined';

function useWorkoutTabView(): [WorkoutTabView | undefined, (v: WorkoutTabView) => void] {
  const s = useAccountSettings();
  return [s?.workoutView, (workoutView) => run(updateAccountSettings({ workoutView }))];
}

/**
 * The workout tab. Each active program (one per type: strength, cardio, mobility) folds open to
 * its weeks and workouts, or, in the combined view, this week's workouts from all of them are
 * one list. Queued, inactive and past programs fold open to theirs. Pick a workout, look it
 * over, start it. While one is running it takes over this tab (timer, the day's exercises, add
 * more, end or discard) until it's ended.
 */
export function Today({ programId: programParam, week: weekParam, dayId: dayParam }: { programId?: string; week?: number; dayId?: string }) {
  const active = useActivePrograms();
  const fulls = useFullPrograms(active?.map((e) => e.program.id) ?? []);
  const session = useWorkoutSession();
  // The workout in progress, whichever program it's in (a one-off's isn't in any list).
  const runningFulls = useFullPrograms(session ? [session.programId] : []);
  const entries = usePrograms();
  const [view, setView] = useWorkoutTabView();
  const [picked, setTag] = useState<string>();
  if (active === undefined || fulls === undefined || session === undefined || runningFulls === undefined || entries === undefined || view === undefined) return null;
  const activeIds = new Set(active.map((e) => e.program.id));
  const all = groupPrograms(entries, activeIds);
  // A tag no program has any more (or another space's) filters nothing.
  const tag = picked !== undefined && [...all.next, ...all.inactive, ...all.past].some((e) => hasTag(e.program, picked)) ? picked : undefined;
  // The tag filter narrows queued, inactive and past programs; current ones always show.
  const groups = tag === undefined ? all : groupPrograms(entries.filter((e) => hasTag(e.program, tag)), activeIds);
  const names = new Map(entries.map((e) => [e.program.id, e.program.name]));
  const others = all.next.length + all.inactive.length + all.past.length;
  const queuedAfter = (f: FullProgram) => lineup(entries).find((l) => l.current.program.id === f.program.id)?.next;

  const running = session ? runningFulls.find((f) => f.program.id === session.programId) : undefined;
  if (running && session) return <WorkoutView full={running} session={session} />;

  const pinned = programParam ? fulls.find((f) => f.program.id === programParam) : undefined;
  const weekOf = (f: FullProgram) => (f === pinned && weekParam && weekParam >= 1 && weekParam <= f.program.weeks ? weekParam : f.currentWeek);
  const day = pinned && dayParam ? pinned.days.find((d) => d.id === dayParam) : undefined;
  if (pinned && day && pinned.program.endedAt === undefined) return <Preview full={pinned} dayId={day.id} week={weekOf(pinned)} />;

  const several = fulls.length > 1;
  return (
    <>
      <Header title="workout" sub={<SpaceChip />} right={<SyncBadge />} />
      <main className="flex flex-col gap-5 p-4">
        <WeekStrip />
        <BackupNudge workoutInProgress={!!session} />
        <div className="-mt-3 flex justify-end gap-1">
          <StartOneOff />
          <Button size="sm" variant="ghost" onClick={() => go({ name: 'timer' })}>
            ⏱ timers
          </Button>
          <QuickLogWeight />
        </div>
        <CheckInCard />
        {fulls.length === 0 && <NoCurrent hasOthers={others > 0} justEnded={all.next.length === 0 ? all.past[0] : undefined} />}
        {several && (
          <Segmented<WorkoutTabView>
            label="show"
            value={view}
            onChange={setView}
            options={[
              { value: 'programs', label: 'by program' },
              { value: 'combined', label: 'combined' },
            ]}
          />
        )}
        {several && view === 'combined' ? (
          <Combined fulls={fulls} queuedAfter={queuedAfter} />
        ) : (
          fulls.map((f) => (
            <CurrentProgram key={f.program.id} full={f} week={weekOf(f)} pinned={f === pinned && weekParam !== undefined} next={queuedAfter(f)} several={several} />
          ))
        )}
        <TagFilter programs={[...all.next, ...all.inactive, ...all.past].map((e) => e.program)} tag={tag} onChange={setTag} />
        <ProgramGroup title="queued" entries={groups.next} names={names} />
        <ProgramGroup title="inactive" entries={groups.inactive} names={names} />
        <ProgramGroup title="past programs" entries={groups.past} names={names} />
        <RecentlyDeleted />
        {(fulls.length > 0 || others > 0) && <AddProgram />}
      </main>
    </>
  );
}

/**
 * No current program: the one that just ended, start one, or pick one from the lists below. While
 * the space loads with the phone's own programs usable, or which space to show isn't known yet,
 * its programs may be on their way: it says so.
 */
function NoCurrent({ hasOthers, justEnded }: { hasOthers: boolean; justEnded?: ProgramEntry }) {
  const canEdit = useCanEdit();
  const loading = useSaysLoading();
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
  if (loading) return <SpaceLoadingNote />;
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
function CurrentProgram({ full, week, pinned, next, several }: { full: FullProgram; week: number; pinned: boolean; next?: ProgramEntry; several: boolean }) {
  const [options, setOptions] = useState(false);
  const p = full.program;
  const days = [...full.days].sort((a, b) => a.order - b.order).filter((d) => dayHasWork(full, d.id, week) || d.notes);
  const suggested = nextDay(full, week);
  const allDone = suggested === null;
  const ended = p.endedAt !== undefined;
  return (
    <Accordion title={several ? `current ${programType(p)} program` : 'current program'} defaultOpen>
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
                      onClick={() => go({ name: 'today', programId: p.id, week, dayId: d.id })}
                      className={cx('flex w-full items-center gap-3 rounded-xl border bg-base/30 p-3 text-left active:bg-raised', d.id === suggested?.id ? 'border-ink' : 'border-line', done && 'opacity-60')}
                    >
                      <span className="min-w-0 flex-1">
                        <span className="block truncate text-lg font-bold">{d.name}</span>
                        <span className="text-sm text-dim">
                          {dayTypeLabel(full.program, d)} · {count} exercise{count === 1 ? '' : 's'}
                        </span>
                      </span>
                      {done ? <DoneMark skipped={isDaySkipped(full, d.id, week)} /> : d.id === suggested?.id && <span className="text-sm font-semibold">up next</span>}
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

/** On a workout with nothing left to do that week: it was done, or skipped. */
function DoneMark({ skipped }: { skipped: boolean }) {
  return skipped ? <span className="font-semibold text-dim">skipped</span> : <span className="font-semibold text-hit">✓ done</span>;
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

/**
 * Combined view: this week's workouts from every active program in one list, each tagged with its
 * type and program. Unfinished first (each program's suggested next one marked), done last.
 */
function Combined({ fulls, queuedAfter }: { fulls: FullProgram[]; queuedAfter: (f: FullProgram) => ProgramEntry | undefined }) {
  const [options, setOptions] = useState<FullProgram | null>(null);
  const rows = fulls.flatMap((f) => {
    const week = f.currentWeek;
    const suggested = nextDay(f, week);
    return [...f.days]
      .sort((a, b) => a.order - b.order)
      .filter((d) => dayHasWork(f, d.id, week))
      .map((d) => ({ f, d, week, done: isDayComplete(f, d.id, week), suggested: d.id === suggested?.id }));
  });
  const ordered = [...rows.filter((r) => !r.done), ...rows.filter((r) => r.done)];
  return (
    <section aria-label="this week, all programs" className="flex flex-col gap-3">
      <ul className="flex flex-col gap-2" aria-label="active programs">
        {fulls.map((f) => (
          <li key={f.program.id} className="flex flex-col gap-2 rounded-2xl border border-line bg-panel px-4 py-3">
            <div className="flex items-center gap-3">
              <span className="min-w-0 flex-1">
                <span className="block text-xs font-semibold uppercase tracking-wide text-dim">{programType(f.program)}</span>
                <span className="block truncate font-bold">{f.program.name}</span>
                <span className="text-sm text-dim">
                  on week {f.currentWeek} of {f.program.weeks}
                </span>
              </span>
              <Button size="sm" variant="ghost" label={`${f.program.name} options`} onClick={() => setOptions(f)}>
                ⋯
              </Button>
            </div>
            {isProgramComplete(f) && <Finished full={f} next={queuedAfter(f)} />}
          </li>
        ))}
      </ul>
      <ul className="flex flex-col gap-2" aria-label="this week's workouts">
        {ordered.map(({ f, d, week, done, suggested }) => {
          const count = sortedExercisesFor(f, d.id, week).length;
          return (
            <li key={d.id}>
              <button
                type="button"
                onClick={() => go({ name: 'today', programId: f.program.id, week, dayId: d.id })}
                className={cx('flex w-full items-center gap-3 rounded-xl border bg-base/30 p-3 text-left active:bg-raised', suggested ? 'border-ink' : 'border-line', done && 'opacity-60')}
              >
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-lg font-bold">{d.name}</span>
                  <span className="block truncate text-sm text-dim">
                    {programType(f.program)} · {f.program.name} · {count} exercise{count === 1 ? '' : 's'}
                  </span>
                </span>
                {done ? <DoneMark skipped={isDaySkipped(f, d.id, week)} /> : suggested && <span className="text-sm font-semibold">up next</span>}
                <span className="text-2xl text-dim">›</span>
              </button>
            </li>
          );
        })}
      </ul>
      <ProgramSheet program={options?.program} onClose={() => setOptions(null)} />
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
            onClick={() => go(w === full.currentWeek ? { name: 'today' } : { name: 'today', programId: full.program.id, week: w }, true)}
            className={cx(
              'flex h-10 min-w-10 items-center justify-center rounded-full border px-3 text-sm font-semibold',
              w === week ? 'border-ink bg-ink text-on-ink' : done ? 'border-hit text-hit' : 'border-line text-ink',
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

/** The chosen workout, before starting it: start it, or skip it so the program moves on without it. */
function Preview({ full, dayId, week }: { full: FullProgram; dayId: string; week: number }) {
  const day = full.days.find((d) => d.id === dayId);
  const logs = new Map(full.logs.map((l) => [l.setPlanId, l]));
  const hasWork = dayHasWork(full, dayId, week);
  const done = hasWork && isDayComplete(full, dayId, week);
  const skipped = isDaySkipped(full, dayId, week);
  // Some of it is logged already (say, on another phone): only the rest is skipped.
  const started = dayHasDoneSets(full, dayId, week);
  // Not ahead of time: skipped sets fix their week's goals, so it would miss progress made before it.
  const canSkip = hasWork && !done && week === full.currentWeek;
  const reopens = skipped && canUnskip(full, week);
  const name = day?.name ?? 'workout';
  const start = async () => {
    // Doing a skipped workout after all: its sets are open again.
    if (reopens) await unskipDay(full.program.id, dayId, week);
    await startWorkout(full.program.id, dayId, week);
    go({ name: 'today' }, true);
  };
  const skip = async () => {
    await withUndo(started ? `rest of ${name} skipped` : `${name} skipped`, () => finishDay(full.program.id, dayId, week));
    // Not pinned to this week, so the tab moves on when that was its last workout.
    go({ name: 'today' }, true);
  };
  return (
    <>
      <Header title={day?.name ?? 'workout'} sub={`${full.program.name} · week ${week} of ${full.program.weeks}`} back={{ name: 'today', programId: full.program.id, week }} />
      <main className="flex flex-col gap-3 p-4">
        {done && !skipped && <div className="rounded-2xl border border-hit p-3 font-semibold text-hit">already done this week.</div>}
        {skipped && <div className="rounded-2xl border border-line p-3 font-semibold text-dim">skipped this week.{reopens && ' start it to do it after all.'}</div>}
        <DayNotes full={full} dayId={dayId} week={week} />
        {hasWork && (
          <Button
            variant="primary"
            size="lg"
            onClick={() => {
              unlockAudio();
              run(start());
            }}
          >
            ▶ start workout
          </Button>
        )}
        {canSkip && <Button onClick={() => run(skip())}>{started ? 'skip the rest' : 'skip workout'}</Button>}
        {reopens && <Button onClick={() => run(withUndo(`${name} unskipped`, () => unskipDay(full.program.id, dayId, week)))}>unskip workout</Button>}
        <Button variant="ghost" onClick={() => go({ name: 'today', programId: full.program.id, week }, true)}>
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
  const oneOff = isOneOffs(full.program.id);
  const empty = sortedExercisesFor(full, session.dayId, session.week).length === 0;
  const complete = isDayComplete(full, session.dayId, session.week);
  const end = () =>
    run(
      withUndo(`workout done · ${fmtDuration(activeMs(session))}`, () => finishWorkout()).then(stopRest),
    );
  return (
    <>
      <Header title={day?.name ?? 'workout'} sub={oneOff ? 'one-off workout' : `${full.program.name} · week ${session.week}`} below={<WorkoutBar session={session} />} />
      <main className="flex flex-col gap-3 p-4">
        {paused && <div className="rounded-2xl border border-miss p-3 text-center font-semibold text-miss">paused. resume to keep logging.</div>}
        <DayNotes full={full} dayId={session.dayId} week={session.week} />
        {complete && !paused && !empty && <div className="rounded-2xl border border-hit p-3 text-center font-semibold text-hit">every set logged. add more, or end the workout.</div>}
        <ExerciseList
          full={full}
          dayId={session.dayId}
          week={session.week}
          logs={logs}
          onOpen={paused ? undefined : (ex) => go({ name: 'log', exerciseId: ex.id, week: session.week })}
          emptyText={oneOff ? 'add the exercises you do as you go.' : undefined}
        />
        <Button disabled={paused} onClick={() => setAdding(true)}>
          + add exercise
        </Button>
        {!empty && (
          <Button variant={complete ? 'hit' : 'primary'} size="lg" onClick={end}>
            end workout
          </Button>
        )}
        {!complete && <div className="-mt-2 text-center text-sm text-dim">sets you haven't logged are marked skipped.</div>}
        <Button
          variant="ghost"
          onClick={() =>
            run(
              withUndo('workout discarded', () => discardWorkout()).then(stopRest),
            )
          }
        >
          discard workout
        </Button>
      </main>
      {adding && <AddExerciseSheet dayId={session.dayId} week={session.week} oneOff={oneOff} onClose={() => setAdding(false)} />}
    </>
  );
}

/** Adds an exercise to the workout in progress: just this once, or to this workout every week from now on. */
function AddExerciseSheet({ dayId, week, oneOff, onClose }: { dayId: string; week: number; oneOff: boolean; onClose: () => void }) {
  // A one-off is only ever this once: nothing to keep it in.
  const [keep, setKeep] = useState(oneOff);
  const unit = useAccountSettings()?.unit;
  return (
    <BottomSheet open onClose={onClose} title="add exercise">
      {!oneOff && (
        <label className="flex items-center gap-3 rounded-xl border border-line p-3">
          <input type="checkbox" className="h-5 w-5" checked={keep} onChange={(e) => setKeep(e.target.checked)} />
          <span>
            <span className="block font-semibold">keep it in this workout</span>
            <span className="text-sm text-dim">{keep ? 'added to this workout from this week on.' : 'just this time.'}</span>
          </span>
        </label>
      )}
      <ExerciseForm
        initial={{ ...blankExercise(unit), defaultSets: 3 }}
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

function ExerciseList({
  full,
  dayId,
  week,
  logs,
  onOpen,
  emptyText,
}: {
  full: FullProgram;
  dayId: string;
  week: number;
  logs: Map<string, SetLog>;
  onOpen?: (ex: Exercise) => void;
  /** Said instead of the day's notes when it has no exercises. */
  emptyText?: string;
}) {
  const canEdit = useCanEdit();
  const exercises = sortedExercisesFor(full, dayId, week);
  const day = full.days.find((d) => d.id === dayId);
  if (exercises.length === 0 && emptyText) return <Empty>{emptyText}</Empty>;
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
  const labels = supersetLabels(exercises);
  const card = (ex: Exercise) => {
    const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week).sort((a, b) => a.setNumber - b.setNumber);
    const next = plans.find((p) => !logs.has(p.id));
    const goal = next ?? plans[0];
    const body = (
      <>
        <div className="min-w-0 flex-1">
          <div className="truncate text-xl font-bold">
            {labels.has(ex.id) && <span className="mr-1 rounded-md bg-raised px-1.5 py-0.5 text-base text-dim">{labels.get(ex.id)}</span>}{labels.has(ex.id) && ' '}
            {ex.name}
          </div>
          {ex.swapOf && <InsteadOf full={full} ex={ex} />}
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
    const cls = cx('flex w-full items-center gap-3 rounded-2xl border bg-panel p-4 text-left', next ? 'border-line' : 'border-line/50 opacity-70');
    return onOpen ? (
      <button type="button" onClick={() => onOpen(ex)} className={cx(cls, 'active:bg-raised')}>
        {body}
      </button>
    ) : (
      <div className={cls}>{body}</div>
    );
  };
  return (
    <ul className="flex flex-col gap-3">
      {groupSupersets(exercises).map((group) =>
        group.length === 1 ? (
          <li key={group[0]!.id}>{card(group[0]!)}</li>
        ) : (
          <li key={group[0]!.id}>
            <section aria-label="superset" className="flex flex-col gap-2 rounded-3xl border-2 border-dashed border-line p-2">
              <div className="px-2 pt-1 text-sm font-semibold uppercase tracking-wide text-dim">
                ⛓ superset · one set of each in turn{supersetRest(group) > 0 && `, rest ${formatSeconds(supersetRest(group))} after each round`}
              </div>
              {group.map((ex) => (
                <div key={ex.id}>{card(ex)}</div>
              ))}
            </section>
          </li>
        ),
      )}
    </ul>
  );
}

/**
 * Starts a one-off workout: one that isn't in any program. Name it, and start it blank or like
 * an earlier one-off (its exercises, aiming at what was done then).
 */
function StartOneOff() {
  const [open, setOpen] = useState(false);
  const [name, setName] = useState('');
  const [from, setFrom] = useState<string | undefined>(undefined);
  const past = useLiveQuery(() => (open ? pastOneOffs() : Promise.resolve([])), [open]);
  const close = () => {
    setOpen(false);
    setName('');
    setFrom(undefined);
  };
  const start = () => {
    unlockAudio();
    run(startOneOff({ name, from }).then(close));
  };
  const options = [{ dayId: undefined, name: 'blank', detail: 'add exercises as you go' }, ...(past ?? []).map((p) => ({ dayId: p.dayId, name: `same as ${p.name}`, detail: `${new Date(p.at).toLocaleDateString([], { month: 'short', day: 'numeric' })} · ${p.exercises.join(', ')}` }))];
  return (
    <>
      <Button size="sm" variant="ghost" onClick={() => setOpen(true)}>
        ＋ one-off
      </Button>
      <BottomSheet open={open} onClose={close} title="one-off workout">
        <p className="text-dim">a workout of your own, outside any program. it shows on the calendar and in your history like any other.</p>
        <Field label="name">
          <input className={inputCls} value={name} placeholder="workout" onChange={(e) => setName(e.target.value)} />
        </Field>
        <div role="radiogroup" aria-label="start from" className="flex flex-col gap-2">
          {options.map((o) => (
            <button
              key={o.dayId ?? 'blank'}
              type="button"
              role="radio"
              aria-checked={from === o.dayId}
              onClick={() => {
                setFrom(o.dayId);
                if (o.dayId && !name.trim()) setName(past?.find((p) => p.dayId === o.dayId)?.name ?? '');
              }}
              className={cx('flex flex-col rounded-xl border p-3 text-left', from === o.dayId ? 'border-ink bg-raised' : 'border-line')}
            >
              <span className="font-semibold">{o.name}</span>
              <span className="truncate text-sm text-dim">{o.detail}</span>
            </button>
          ))}
        </div>
        <Button variant="primary" size="lg" onClick={start}>
          ▶ start workout
        </Button>
        <Button onClick={() => go({ name: 'workoutTemplates' })}>pick a workout template ›</Button>
      </BottomSheet>
    </>
  );
}
