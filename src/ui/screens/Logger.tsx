import { useEffect, useRef, useState } from 'react';
import { effectiveGoal, goalResult, hitGoal } from '../../domain/goals';
import { formatSeconds } from '../../domain/repRange';
import type { Exercise, GoalValues, SetLog, SetPlan } from '../../domain/types';
import { clearLog, lastWeightFor, logSet, type Actuals, type FullProgram } from '../../db/repo';
import { undoable } from '../../db/undo';
import { completeIfDone } from '../../db/workout';
import { WorkoutBar, fmtDuration, useWorkoutSession } from '../components/WorkoutBar';
import { useCanEdit } from '../../sync/status';
import { Button, Empty, Header, Stepper } from '../components/ui';
import { cx, fmtGoal } from '../format';
import { run, useActiveProgramId, useProgram } from '../hooks';
import { beep, clock, startRest, stopRest, unlockAudio } from '../restTimer';
import { go } from '../router';
import { showToast } from '../toast';
import { sortedExercisesFor } from './Today';

export function Logger({ exerciseId, week }: { exerciseId: string; week: number }) {
  const activeId = useActiveProgramId();
  const full = useProgram(activeId);
  if (activeId === undefined || full === undefined) return null;
  const ex = full?.exercises.find((e) => e.id === exerciseId);
  if (!full || !ex) {
    return (
      <>
        <Header title="exercise" back={{ name: 'today' }} />
        <div className="p-4">
          <Empty>this exercise isn’t in the active program anymore.</Empty>
        </div>
      </>
    );
  }
  return <ExerciseLogger key={`${ex.id}-${week}`} full={full} ex={ex} week={week} />;
}

function initialValues(goal: GoalValues, fallbackWeight: number | undefined): Required<Actuals> {
  return { weight: goal.weight ?? fallbackWeight ?? 0, reps: goal.reps ?? 0, time: goal.time ?? 0 };
}

function actualsFor(ex: Exercise, v: Required<Actuals>): Actuals {
  switch (ex.metric) {
    case 'weight_reps':
      return { weight: v.weight, reps: v.reps };
    case 'reps_only':
      return { reps: v.reps };
    case 'time':
      return { time: v.time };
  }
}

function ExerciseLogger({ full, ex, week }: { full: FullProgram; ex: Exercise; week: number }) {
  const session = useWorkoutSession();
  const paused = session?.pausedAt !== undefined;
  const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week).sort((a, b) => a.setNumber - b.setNumber);
  const logs = new Map(full.logs.filter((l) => l.exerciseId === ex.id).map((l) => [l.setPlanId, l]));
  const firstOpen = plans.find((p) => !logs.has(p.id));
  const [selected, setSelected] = useState<string | undefined>();
  const active = plans.find((p) => p.id === selected) ?? firstOpen;

  const dayExercises = sortedExercisesFor(full, ex.dayId, week);
  const allLogged = new Set(full.logs.map((l) => l.setPlanId));
  const nextEx = dayExercises.find((e) => e.id !== ex.id && full.plans.some((p) => p.exerciseId === e.id && p.week === week && !allLogged.has(p.id)));

  return (
    <>
      <Header
        title={ex.name}
        sub={`week ${week} · ${ex.repRange}${ex.restSeconds ? ` · rest ${formatSeconds(ex.restSeconds)}` : ''}`}
        back={{ name: 'today' }}
        below={session ? <WorkoutBar session={session} /> : undefined}
      />
      <main className="flex flex-col gap-3 p-4">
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
              paused={paused}
              onDone={() => setSelected(undefined)}
            />
          ) : (
            <SetRow key={p.id} ex={ex} plan={p} log={logs.get(p.id)} onTap={() => setSelected(p.id)} />
          ),
        )}
        {plans.length === 0 && <Empty>no sets this week.</Empty>}
        {!firstOpen && plans.length > 0 && (
          <div className="mt-2 flex flex-col gap-3">
            <div className="text-center font-semibold text-hit">all sets logged</div>
            {nextEx ? (
              <Button variant="primary" size="lg" onClick={() => go({ name: 'log', exerciseId: nextEx.id, week }, true)}>
                next: {nextEx.name} ›
              </Button>
            ) : (
              <Button variant="primary" size="lg" onClick={() => go({ name: 'today' })}>
                back to today
              </Button>
            )}
          </div>
        )}
        <Button variant="ghost" size="sm" onClick={() => go({ name: 'editExercise', programId: full.program.id, exerciseId: ex.id })}>
          <ExerciseLinkLabel />
        </Button>
      </main>
    </>
  );
}

function statusOf(ex: Exercise, plan: SetPlan, log: SetLog | undefined): 'open' | 'hit' | 'miss' | 'skip' {
  if (!log) return 'open';
  if (!log.done) return 'skip';
  return hitGoal(ex.metric, effectiveGoal(plan), log) ? 'hit' : 'miss';
}

function SetRow({ ex, plan, log, onTap }: { ex: Exercise; plan: SetPlan; log?: SetLog; onTap: () => void }) {
  const status = statusOf(ex, plan, log);
  const actual = log && log.done ? fmtGoal(ex, { weight: log.actualWeight, reps: log.actualReps, time: log.actualTime }) : undefined;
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
  paused,
  onDone,
}: {
  full: FullProgram;
  ex: Exercise;
  plan: SetPlan;
  log?: SetLog;
  isLast: boolean;
  hasNext: boolean;
  paused: boolean;
  onDone: () => void;
}) {
  const goal = effectiveGoal(plan);
  const goalValues = initialValues(goal, lastWeightFor(full, ex.id));
  const [v, setV] = useState<Required<Actuals>>(
    log ? { weight: log.actualWeight ?? goalValues.weight, reps: log.actualReps ?? goalValues.reps, time: log.actualTime ?? goalValues.time } : goalValues,
  );
  const matchesGoal = ex.metric === 'weight_reps' ? v.weight === goalValues.weight && v.reps === goalValues.reps : ex.metric === 'reps_only' ? v.reps === goalValues.reps : v.time === goalValues.time;

  const submit = (done: boolean) => {
    unlockAudio();
    const actual = done ? actualsFor(ex, v) : {};
    run(
      logSet(plan.id, actual, done).then(() => {
        if (!log && (!isLast || hasNext)) startRest(ex.restSeconds, ex.name);
        else if (!log) stopRest();
        if (done && !log) celebrate(ex, goal, actual);
        onDone();
        return completeIfDone().then((w) => {
          if (!w) return;
          stopRest();
          showToast(`workout done · ${fmtDuration(w.activeMs)}`);
          go({ name: 'today' }, true);
        });
      }),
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
        <Stepper label="weight" suffix={ex.progression.unit} value={v.weight} step={ex.progression.increment > 0 ? ex.progression.increment : 5} onChange={(weight) => setV({ ...v, weight })} />
      )}
      {(ex.metric === 'weight_reps' || ex.metric === 'reps_only') && <Stepper label="reps" value={v.reps} step={1} onChange={(reps) => setV({ ...v, reps })} />}
      {ex.metric === 'time' && (
        <>
          <Stepper label="time" suffix="sec" value={v.time} step={5} onChange={(time) => setV({ ...v, time })} />
          <SetTimer goal={goal.time} onStop={(time) => setV({ ...v, time })} />
        </>
      )}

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
            <Button variant="danger" className="flex-1" onClick={() => run(undoable(`set ${plan.setNumber} cleared`, () => clearLog(plan.id)).then(onDone))}>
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

/** A little cheer when a set meets or beats its goal. Misses go quietly into the report. */
function celebrate(ex: Exercise, goal: GoalValues, actual: Actuals) {
  const r = goalResult(ex.metric, goal, { actualWeight: actual.weight, actualReps: actual.reps, actualTime: actual.time, done: true });
  if (r !== 'at' && r !== 'above') return;
  const options = CHEERS[r];
  showToast(options[Math.floor(Math.random() * options.length)] ?? options[0]!);
}

/** Optional count-up timer for timed sets. Beeps when the goal is reached. */
function SetTimer({ goal, onStop }: { goal?: number; onStop: (seconds: number) => void }) {
  const [startedAt, setStartedAt] = useState<number | null>(null);
  const [now, setNow] = useState(Date.now());
  const beeped = useRef(false);
  useEffect(() => {
    if (startedAt === null) return;
    const id = setInterval(() => setNow(Date.now()), 200);
    return () => clearInterval(id);
  }, [startedAt]);
  const elapsed = startedAt === null ? 0 : Math.floor((now - startedAt) / 1000);
  useEffect(() => {
    if (startedAt !== null && goal !== undefined && elapsed >= goal && !beeped.current) {
      beeped.current = true;
      beep(2);
    }
  }, [elapsed, goal, startedAt]);

  if (startedAt === null) {
    return (
      <Button
        onClick={() => {
          unlockAudio();
          beeped.current = false;
          setNow(Date.now());
          setStartedAt(Date.now());
        }}
      >
        ▶ start timer
      </Button>
    );
  }
  return (
    <button
      type="button"
      onClick={() => {
        onStop(elapsed);
        setStartedAt(null);
      }}
      className={cx('h-20 rounded-xl border-2 text-4xl font-bold tabular-nums', goal !== undefined && elapsed >= goal ? 'border-hit text-hit' : 'border-ink')}
    >
      {clock(elapsed)} <span className="text-base font-semibold">tap to stop</span>
    </button>
  );
}

function ExerciseLinkLabel() {
  return <>{useCanEdit() ? 'edit exercise / goals' : 'exercise details'}</>;
}
