import { useEffect, useRef, useState } from 'react';
import { effectiveGoal, hitGoal } from '../../domain/goals';
import { formatSeconds } from '../../domain/repRange';
import type { Exercise, GoalValues, SetLog, SetPlan } from '../../domain/types';
import { changeSetCount, clearLog, lastWeightFor, unswap, type Actuals, type FullProgram } from '../../db/repo';
import { logSetWithOutcome, type SetOutcome } from '../../db/stats';
import type { NewRecord } from '../../domain/stats';
import { WorkoutBar, useWorkoutSession } from '../components/WorkoutBar';
import { useCanEdit } from '../../sync/status';
import { Button, Empty, Header, Stepper } from '../components/ui';
import { isOneOffs } from '../../domain/oneOff';
import { cx, fmtGoal, fmtResult } from '../format';
import { emomRounds, resultKind, timerSeconds } from '../../domain/intervals';
import { IntervalRunner } from '../components/IntervalRunner';
import { run, useAccountSettings, useProgramOfExercise } from '../hooks';
import { beep, clock, startRest, stopRest, tone, unlockAudio } from '../restTimer';
import { go } from '../router';
import { showToast, withUndo } from '../toast';
import { SIDE, perSideOf } from '../../domain/perSide';
import { usesBar } from '../../domain/plates';
import { PlateLine, WarmupRow } from '../components/Plates';
import { InsteadOf, SwapTodaySheet, plannedName } from '../swap';
import { sortedExercisesFor } from './Today';
import { ExerciseNotes, WorkoutNote } from '../notes';
import { afterSupersetSet, supersetOf, supersetRest } from '../../domain/superset';
import { nextExercise, restFor } from '../../domain/afterSet';

export function Logger({ exerciseId, week }: { exerciseId: string; week: number }) {
  const full = useProgramOfExercise(exerciseId);
  if (full === undefined) return null;
  const ex = full?.exercises.find((e) => e.id === exerciseId);
  if (!full || !ex) {
    return (
      <>
        <Header title="exercise" back={{ name: 'today' }} />
        <div className="p-4">
          <Empty>this exercise isn’t in its program anymore.</Empty>
        </div>
      </>
    );
  }
  return <ExerciseLogger key={`${ex.id}-${week}`} full={full} ex={ex} week={week} />;
}

function initialValues(goal: GoalValues, fallbackWeight: number | undefined): Required<Actuals> {
  return { weight: goal.weight ?? fallbackWeight ?? 0, reps: goal.reps ?? 0, time: goal.time ?? 0, rounds: 0 };
}

function actualsFor(ex: Exercise, v: Required<Actuals>): Actuals {
  switch (ex.metric) {
    case 'weight_reps':
      return { weight: v.weight, reps: v.reps };
    case 'reps_only':
      return { reps: v.reps };
    case 'time':
      return { time: v.time };
    case 'interval':
      switch (ex.timer ? resultKind(ex.timer) : 'time') {
        case 'amrap':
          return { rounds: v.rounds, reps: v.reps };
        case 'emom':
          return { rounds: v.rounds };
        case 'tabata':
          return { reps: v.reps };
        case 'time':
          return { time: v.time };
      }
  }
}

function ExerciseLogger({ full, ex, week }: { full: FullProgram; ex: Exercise; week: number }) {
  const session = useWorkoutSession();
  const paused = session?.pausedAt !== undefined;
  const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week).sort((a, b) => a.setNumber - b.setNumber);
  const logs = new Map(full.logs.filter((l) => l.exerciseId === ex.id).map((l) => [l.setPlanId, l]));
  const firstOpen = plans.find((p) => !logs.has(p.id));
  const [selected, setSelected] = useState<string | undefined>();
  const [swapping, setSwapping] = useState(false);
  const canEdit = useCanEdit();
  const active = plans.find((p) => p.id === selected) ?? firstOpen;

  const dayExercises = sortedExercisesFor(full, ex.dayId, week);
  const allLogged = new Set(full.logs.map((l) => l.setPlanId));
  /** Whether an exercise has a set left this week, besides `except` (a set being logged). */
  const hasSetLeft = (exerciseId: string, except?: string) => full.plans.some((p) => p.exerciseId === exerciseId && p.week === week && p.id !== except && !allLogged.has(p.id));
  const superset = supersetOf(dayExercises, ex.id);
  const nextEx = nextExercise({ day: dayExercises, plans: full.plans.filter((p) => p.week === week), logged: allLogged, exerciseId: ex.id });
  // An exercise with no sets this week isn't in the day's list, but still shows its rest.
  const rest = restFor(dayExercises.some((e) => e.id === ex.id) ? dayExercises : [ex], ex.id);
  // Quick swap: today's open sets as another exercise. Not for a timer, an ended program or a past week.
  const canSwap = ex.metric !== 'interval' && full.program.endedAt === undefined && firstOpen !== undefined && week >= full.currentWeek;
  // Undo a swap while nothing's logged on it: the trainer, or whoever made it in this workout.
  const canUnswap = ex.swapOf !== undefined && !plans.some((p) => logs.has(p.id)) && (canEdit || (session != null && ex.createdAt >= session.startedAt));
  // Warm-ups: before any set of the week is logged, up to the first set's weight.
  const warmupFor = ex.metric === 'weight_reps' && usesBar(ex) && plans.length > 0 && !plans.some((p) => logs.has(p.id)) ? (effectiveGoal(plans[0]!).weight ?? lastWeightFor(full, ex.id)) : undefined;

  return (
    <>
      <Header
        title={ex.name}
        sub={`${isOneOffs(full.program.id) ? '' : `week ${week} · `}${ex.repRange}${rest.seconds ? ` · rest ${formatSeconds(rest.seconds)}${rest.perRound ? ' per round' : ''}` : ''}`}
        back={{ name: 'today' }}
        below={session ? <WorkoutBar session={session} /> : undefined}
      />
      <main className="flex flex-col gap-3 p-4">
        {ex.swapOf && (
          <div className="flex items-center gap-2">
            <div className="min-w-0 flex-1">
              <InsteadOf full={full} ex={ex} />
            </div>
            {canUnswap && (
              <Button variant="ghost" size="sm" onClick={() => run(unswap(ex.id).then((back) => go(back ? { name: 'log', exerciseId: back, week } : { name: 'today' }, true)))}>
                undo swap
              </Button>
            )}
          </div>
        )}
        {superset && <SupersetBar superset={superset} current={ex.id} week={week} />}
        <ExerciseNotes ex={ex} />
        {warmupFor !== undefined && session !== undefined && <WarmupRow ex={ex} work={warmupFor} tickKey={`${ex.id}|${week}|${session?.startedAt ?? ''}`} />}
        {plans.map((p) =>
          p.id === active?.id ? (
            <ActiveSet
              key={p.id}
              full={full}
              ex={ex}
              plan={p}
              log={logs.get(p.id)}
              isLast={plans.filter((x) => !logs.has(x.id) && x.id !== p.id).length === 0}
              hasNext={nextEx !== undefined}
              superset={superset}
              hasSetLeft={hasSetLeft}
              paused={paused}
              onDone={() => setSelected(undefined)}
            />
          ) : (
            <SetRow key={p.id} ex={ex} plan={p} log={logs.get(p.id)} onTap={() => setSelected(p.id)} />
          ),
        )}
        {plans.length === 0 && <Empty>no sets this week.</Empty>}
        <Button disabled={paused} onClick={() => run(changeSetCount(ex.id, week, 1, 'week'))}>
          + add set
        </Button>
        <WorkoutNote ex={ex} week={week} />
        {!firstOpen && plans.length > 0 && <div className="text-center font-semibold text-hit">all sets logged</div>}
        {!firstOpen && plans.length > 0 && (
          <div className="flex flex-col gap-3">
            {nextEx ? (
              <Button variant="primary" size="lg" onClick={() => go({ name: 'log', exerciseId: nextEx.id, week }, true)}>
                next: {nextEx.name} ›
              </Button>
            ) : (
              <Button variant="primary" size="lg" onClick={() => go({ name: 'today' })}>
                {session ? 'back to the workout' : 'back'}
              </Button>
            )}
          </div>
        )}
        <div className="flex gap-2">
          {canSwap && (
            <Button variant="ghost" size="sm" className="flex-1" disabled={paused} onClick={() => setSwapping(true)}>
              ↔ swap
            </Button>
          )}
          <Button variant="ghost" size="sm" className="flex-1" onClick={() => go({ name: 'editExercise', programId: full.program.id, exerciseId: ex.id })}>
            <ExerciseLinkLabel />
          </Button>
        </div>
        {canSwap && <SwapTodaySheet open={swapping} onClose={() => setSwapping(false)} ex={ex} week={week} plannedAs={plannedName(full, ex) ?? ex.name} />}
      </main>
    </>
  );
}

/** The superset this exercise is in: each of its exercises in order, this one marked. Tap one to go to it. */
function SupersetBar({ superset, current, week }: { superset: Exercise[]; current: string; week: number }) {
  return (
    <nav aria-label="superset" className="flex flex-col gap-2 rounded-2xl border-2 border-dashed border-line p-3">
      <div className="text-sm font-semibold uppercase tracking-wide text-dim">⛓ superset · one set of each, then rest</div>
      <div className="flex flex-wrap gap-1.5">
        {superset.map((e) => (
          <button
            key={e.id}
            type="button"
            aria-current={e.id === current ? 'step' : undefined}
            onClick={() => e.id !== current && go({ name: 'log', exerciseId: e.id, week }, true)}
            className={cx('max-w-full truncate rounded-full border px-3 py-1 text-sm font-semibold', e.id === current ? 'border-ink bg-ink text-on-ink' : 'border-line text-ink')}
          >
            {e.name}
          </button>
        ))}
      </div>
    </nav>
  );
}

function statusOf(ex: Exercise, plan: SetPlan, log: SetLog | undefined): 'open' | 'hit' | 'miss' | 'skip' {
  if (!log) return 'open';
  if (!log.done) return 'skip';
  return hitGoal(ex.metric, effectiveGoal(plan), log) ? 'hit' : 'miss';
}

function SetRow({ ex, plan, log, onTap }: { ex: Exercise; plan: SetPlan; log?: SetLog; onTap: () => void }) {
  const status = statusOf(ex, plan, log);
  const actual =
    log && log.done
      ? ex.metric === 'interval'
        ? fmtResult(ex, { reps: log.actualReps, time: log.actualTime, rounds: log.actualRounds })
        : fmtGoal(ex, { weight: log.actualWeight, reps: log.actualReps, time: log.actualTime })
      : undefined;
  return (
    <button
      type="button"
      onClick={onTap}
      aria-label={`set ${plan.setNumber}`}
      className={cx(
        'flex items-center gap-3 rounded-2xl border p-4 text-left',
        status === 'hit' && 'border-hit bg-hit/10',
        status === 'miss' && 'border-miss bg-miss/10',
        status === 'skip' && 'border-line opacity-60',
        status === 'open' && 'border-line bg-panel',
      )}
    >
      <span className="w-14 text-sm font-bold uppercase text-dim">set {plan.setNumber}</span>
      <span className="flex-1">
        <span className={cx('text-xl font-bold', status === 'hit' && 'text-hit', status === 'miss' && 'text-miss')}>
          {status === 'skip' ? 'skipped' : (actual ?? fmtGoal(ex, effectiveGoal(plan)))}
        </span>
        {actual && <span className="ml-2 text-sm text-dim">goal {fmtGoal(ex, effectiveGoal(plan))}</span>}
        {status === 'open' && plan.override && <span className="ml-2 text-sm text-miss">● edited</span>}
      </span>
      <span className="text-xl" aria-hidden>
        {status === 'hit' ? '✓' : status === 'miss' ? '!' : ''}
      </span>
    </button>
  );
}

function ActiveSet({
  full,
  ex,
  plan,
  log,
  isLast,
  hasNext,
  superset,
  hasSetLeft,
  paused,
  onDone,
}: {
  full: FullProgram;
  ex: Exercise;
  plan: SetPlan;
  log?: SetLog;
  isLast: boolean;
  hasNext: boolean;
  /** The superset this exercise is in, in order. */
  superset?: Exercise[];
  hasSetLeft: (exerciseId: string, except?: string) => boolean;
  paused: boolean;
  onDone: () => void;
}) {
  const goal = effectiveGoal(plan);
  const side = perSideOf(ex);
  const base = initialValues(goal, lastWeightFor(full, ex.id));
  // An interval set starts out as the whole timer done: every EMOM round, its full time.
  const goalValues = ex.metric === 'interval' && ex.timer ? { ...base, rounds: resultKind(ex.timer) === 'emom' ? emomRounds(ex.timer) : 0, time: timerSeconds(ex.timer) } : base;
  const [v, setV] = useState<Required<Actuals>>(
    log
      ? { weight: log.actualWeight ?? goalValues.weight, reps: log.actualReps ?? goalValues.reps, time: log.actualTime ?? goalValues.time, rounds: log.actualRounds ?? 0 }
      : goalValues,
  );
  const matchesGoal =
    ex.metric === 'interval'
      ? true
      : ex.metric === 'weight_reps'
        ? v.weight === goalValues.weight && v.reps === goalValues.reps
        : ex.metric === 'reps_only'
          ? v.reps === goalValues.reps
          : v.time === goalValues.time;

  const submit = (done: boolean) => {
    unlockAudio();
    const actual = done ? actualsFor(ex, v) : {};
    run(
      (async () => {
        const outcome = await logSetWithOutcome(plan.id, actual, done);
        // In a superset: straight on to the next exercise in the round, resting once it's done.
        const step = !log && superset ? afterSupersetSet(superset, ex.id, (id) => hasSetLeft(id, plan.id)) : undefined;
        if (step?.next) {
          if (step.rest) startRest(supersetRest(superset!), superset!.map((e) => e.name).join(' + '));
          else stopRest();
        } else if (!log && (!isLast || hasNext)) startRest(superset ? supersetRest(superset) : ex.restSeconds, ex.name);
        else if (!log) stopRest();
        if (done && !log) celebrate(outcome);
        onDone();
        if (step?.next && step.next.id !== ex.id) go({ name: 'log', exerciseId: step.next.id, week: plan.week }, true);
      })(),
    );
  };

  return (
    <section aria-label={`set ${plan.setNumber} logger`} className="flex flex-col gap-4 rounded-2xl border-2 border-ink bg-panel p-4">
      <div className="flex items-baseline justify-between">
        <span className="text-sm font-bold uppercase text-dim">set {plan.setNumber}</span>
        <span className="text-dim">
          goal <span className="font-bold text-ink">{fmtGoal(ex, goal)}</span>
          {plan.override && <span className="ml-1 text-miss">●</span>}
        </span>
      </div>

      {ex.metric === 'weight_reps' && (
        <Stepper label="weight" suffix={`${ex.progression.unit}${side.weight ? SIDE : ''}`} value={v.weight} step={ex.progression.increment > 0 ? ex.progression.increment : 5} onChange={(weight) => setV({ ...v, weight })} />
      )}
      {usesBar(ex) && <PlateLine ex={ex} weight={v.weight} onWeight={(weight) => setV({ ...v, weight })} />}
      {(ex.metric === 'weight_reps' || ex.metric === 'reps_only') && <Stepper label="reps" suffix={side.amount ? 'per side' : undefined} value={v.reps} step={1} onChange={(reps) => setV({ ...v, reps })} />}
      {ex.metric === 'time' && (
        <>
          <Stepper label="time" suffix={`sec${side.amount ? SIDE : ''}`} value={v.time} step={5} onChange={(time) => setV({ ...v, time })} />
          <SetTimer goal={goal.time} onStop={(time) => setV({ ...v, time })} />
        </>
      )}
      {ex.metric === 'interval' && <IntervalSet ex={ex} v={v} setV={setV} />}

      {paused && <div className="text-center font-semibold text-miss">workout paused</div>}
      <Button variant="hit" size="lg" disabled={paused} onClick={() => submit(true)}>
        {log ? '✓ save' : '✓ set complete'}
      </Button>
      <div className="flex gap-2">
        {!matchesGoal && (
          <Button className="flex-1" onClick={() => setV(goalValues)}>
            reset to goal
          </Button>
        )}
        {log ? (
          <>
            <Button className="flex-1" onClick={onDone}>
              cancel
            </Button>
            <Button variant="danger" className="flex-1" onClick={() => run(withUndo(`set ${plan.setNumber} cleared`, () => clearLog(plan.id)).then(onDone))}>
              clear
            </Button>
          </>
        ) : (
          <Button className="flex-1" disabled={paused} onClick={() => submit(false)}>
            skip set
          </Button>
        )}
      </div>
    </section>
  );
}

const CHEERS = {
  at: ['goal hit 💪', 'right on target 🎯', 'nailed it ✅'],
  above: ['beat the goal 🔥', 'above and beyond 🚀', 'more than planned 💥'],
};

const RECORD_LABELS: Record<NewRecord, string> = { heaviest: 'heaviest weight', best1rm: 'best estimated 1RM', mostReps: 'most reps', longest: 'longest time', mostRounds: 'most rounds' };

/** A personal record gets its own toast; otherwise a little cheer when a set meets or beats its goal. Misses go quietly into the report. */
function celebrate({ records, goal }: SetOutcome) {
  if (records.length > 0) {
    showToast(`new PR: ${RECORD_LABELS[records[0]!]} 🏆`);
    return;
  }
  if (goal !== 'at' && goal !== 'above') return;
  const options = CHEERS[goal];
  showToast(options[Math.floor(Math.random() * options.length)] ?? options[0]!);
}

/** Optional count-up timer for timed sets, after the get-ready countdown. Beeps when the goal is reached. */
function SetTimer({ goal, onStop }: { goal?: number; onStop: (seconds: number) => void }) {
  const countdown = useAccountSettings()?.countdown ?? 0;
  // When the count starts: in the future while counting down.
  const [startsAt, setStartsAt] = useState<number | null>(null);
  const [now, setNow] = useState(Date.now());
  const beeped = useRef(false);
  const ticked = useRef(-1);
  useEffect(() => {
    if (startsAt === null) return;
    const id = setInterval(() => setNow(Date.now()), 100);
    return () => clearInterval(id);
  }, [startsAt]);
  const toGo = startsAt === null ? 0 : Math.ceil((startsAt - now) / 1000);
  const elapsed = startsAt === null || toGo > 0 ? 0 : Math.floor((now - startsAt) / 1000);
  useEffect(() => {
    if (startsAt === null || toGo === ticked.current) return;
    ticked.current = toGo;
    if (toGo > 0 && toGo <= 3) tone(660, 120);
    else if (toGo === 0) tone(880, 450);
  }, [toGo, startsAt]);
  useEffect(() => {
    if (startsAt !== null && toGo <= 0 && goal !== undefined && elapsed >= goal && !beeped.current) {
      beeped.current = true;
      beep(2);
    }
  }, [elapsed, goal, startsAt, toGo]);

  if (startsAt === null) {
    return (
      <Button
        onClick={() => {
          unlockAudio();
          beeped.current = false;
          ticked.current = countdown > 0 ? -1 : 0;
          setNow(Date.now());
          setStartsAt(Date.now() + countdown * 1000);
        }}
      >
        ▶ start timer
      </Button>
    );
  }
  if (toGo > 0) {
    return (
      <button type="button" onClick={() => setStartsAt(null)} className="h-20 rounded-xl border-2 border-line bg-raised text-4xl font-bold tabular-nums" aria-label={`get ready, ${toGo}. tap to cancel`}>
        {toGo} <span className="text-base font-semibold">get ready</span>
      </button>
    );
  }
  return (
    <button
      type="button"
      onClick={() => {
        onStop(elapsed);
        setStartsAt(null);
      }}
      className={cx('h-20 rounded-xl border-2 text-4xl font-bold tabular-nums', goal !== undefined && elapsed >= goal ? 'border-hit text-hit' : 'border-ink')}
    >
      {clock(elapsed)} <span className="text-base font-semibold">tap to stop</span>
    </button>
  );
}

/** An interval set: run its timer, then log how it went (filled in from the run). */
function IntervalSet({ ex, v, setV }: { ex: Exercise; v: Required<Actuals>; setV: (v: Required<Actuals>) => void }) {
  const countdown = useAccountSettings()?.countdown ?? 0;
  const [running, setRunning] = useState(false);
  if (!ex.timer) return <Empty>this exercise has no timer set up. edit the exercise to add one.</Empty>;
  const timer = ex.timer;
  const kind = resultKind(timer);
  return (
    <>
      <Button
        variant="primary"
        size="lg"
        onClick={() => {
          unlockAudio();
          stopRest();
          setRunning(true);
        }}
      >
        ▶ start timer
      </Button>
      {running && (
        <IntervalRunner
          timer={timer}
          title={ex.name}
          countdown={countdown}
          doneLabel="log it"
          onClose={(r) => {
            setRunning(false);
            if (!r) return;
            if (kind === 'amrap') setV({ ...v, rounds: r.rounds });
            else if (kind === 'emom') setV({ ...v, rounds: r.emomRounds });
            else if (kind === 'time') setV({ ...v, time: r.seconds });
          }}
        />
      )}
      {kind === 'amrap' && (
        <>
          <Stepper label="rounds" value={v.rounds} step={1} onChange={(rounds) => setV({ ...v, rounds })} />
          <Stepper label="extra reps" value={v.reps} step={1} onChange={(reps) => setV({ ...v, reps })} />
        </>
      )}
      {kind === 'emom' && <Stepper label={`rounds done (of ${emomRounds(timer)})`} value={v.rounds} step={1} onChange={(rounds) => setV({ ...v, rounds })} />}
      {kind === 'tabata' && <Stepper label="reps, lowest round" value={v.reps} step={1} onChange={(reps) => setV({ ...v, reps })} />}
      {kind === 'time' && <Stepper label="time" suffix="sec" value={v.time} step={5} onChange={(time) => setV({ ...v, time })} />}
    </>
  );
}

function ExerciseLinkLabel() {
  return <>{useCanEdit() ? 'edit exercise / goals' : 'exercise details'}</>;
}
