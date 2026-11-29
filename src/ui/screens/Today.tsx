import { useLiveQuery } from 'dexie-react-hooks';
import { db } from '../../db/db';
import { effectiveGoal, hitGoal } from '../../domain/goals';
import { dayHasWork, isDayComplete, nextDay, plansFor } from '../../domain/progress';
import type { Exercise, SetLog, SetPlan } from '../../domain/types';
import { endProgram, finishDay, type FullProgram } from '../../db/repo';
import { undoable } from '../../db/undo';
import { useCanEdit } from '../../sync/status';
import { GetStarted } from '../components/Spaces';
import { Button, Empty, Header } from '../components/ui';
import { cx, fmtGoal } from '../format';
import { run, useActiveProgramId, useProgram } from '../hooks';
import { go } from '../router';

export function SetDots({ ex, plans, logs }: { ex: Exercise; plans: SetPlan[]; logs: Map<string, SetLog> }) {
  return (
    <div className="flex gap-1.5" aria-hidden>
      {plans.map((p) => {
        const log = logs.get(p.id);
        const cls = !log ? 'border-line' : !log.done ? 'border-neutral-600 bg-neutral-700' : hitGoal(ex.metric, effectiveGoal(p), log) ? 'border-hit bg-hit' : 'border-miss bg-miss';
        return <span key={p.id} className={cx('h-3.5 w-3.5 rounded-full border-2', cls)} />;
      })}
    </div>
  );
}

export function sortedExercisesFor(full: FullProgram, dayId: string, week: number): Exercise[] {
  const withPlans = new Set(plansFor(full, dayId, week).map((p) => p.exerciseId));
  return full.exercises.filter((e) => e.dayId === dayId && withPlans.has(e.id)).sort((a, b) => a.order - b.order);
}

export function Today({ week: weekParam, dayId: dayParam }: { week?: number; dayId?: string }) {
  const activeId = useActiveProgramId();
  const full = useProgram(activeId);
  const canEdit = useCanEdit();
  if (activeId === undefined || full === undefined) return null;
  if (!full) {
    return (
      <>
        <Header title="today" />
        <div className="p-4">
          <NoActive />
        </div>
      </>
    );
  }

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
          <Button onClick={() => go({ name: 'edit', programId: full.program.id })}>see results</Button>
        </div>
      </>
    );
  }

  const week = weekParam && weekParam >= 1 && weekParam <= full.program.weeks ? weekParam : full.currentWeek;
  const days = [...full.days].sort((a, b) => a.order - b.order);
  const auto = nextDay(full, week);
  const day = days.find((d) => d.id === dayParam) ?? auto ?? days[0];
  const logs = new Map(full.logs.map((l) => [l.setPlanId, l]));
  const allDone = auto === null;

  return (
    <>
      <Header
        title={day?.name ?? 'today'}
        sub={`${full.program.name} · week ${week} of ${full.program.weeks}`}
        right={
          <div className="flex gap-1">
            <Button size="sm" variant="ghost" label="previous week" disabled={week <= 1} onClick={() => go({ name: 'today', week: week - 1, dayId: day?.id ?? '' })}>
              ‹ wk
            </Button>
            <Button size="sm" variant="ghost" label="next week" disabled={week >= full.program.weeks} onClick={() => go({ name: 'today', week: week + 1, dayId: day?.id ?? '' })}>
              wk ›
            </Button>
          </div>
        }
      />
      <div className="no-scrollbar flex gap-2 overflow-x-auto px-4 py-3" role="tablist" aria-label="days">
        {days.map((d) => {
          const done = dayHasWork(full, d.id, week) && isDayComplete(full, d.id, week);
          return (
            <button
              key={d.id}
              type="button"
              role="tab"
              aria-selected={d.id === day?.id}
              onClick={() => go({ name: 'today', week, dayId: d.id }, true)}
              className={cx('h-10 shrink-0 rounded-full border px-4 text-sm font-semibold', d.id === day?.id ? 'border-ink bg-ink text-black' : 'border-line text-dim')}
            >
              {done && '✓ '}
              {d.name}
            </button>
          );
        })}
      </div>

      <main className="flex flex-col gap-3 px-4 pb-4">
        {allDone && weekParam === undefined && <div className="rounded-2xl border border-hit p-4 font-semibold text-hit">week {week} done. nice.</div>}
        {canEdit && allDone && weekParam === undefined && week === full.program.weeks && (
          <Button variant="primary" size="lg" onClick={() => run(endProgram(full.program.id))}>
            end program &amp; see results
          </Button>
        )}
        {day && <DayView full={full} dayId={day.id} week={week} logs={logs} />}
      </main>
    </>
  );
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

function DayView({ full, dayId, week, logs }: { full: FullProgram; dayId: string; week: number; logs: Map<string, SetLog> }) {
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
  const complete = isDayComplete(full, dayId, week);
  return (
    <>
      <ul className="flex flex-col gap-3">
        {exercises.map((ex) => {
          const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week).sort((a, b) => a.setNumber - b.setNumber);
          const next = plans.find((p) => !logs.has(p.id));
          const goal = next ?? plans[0];
          return (
            <li key={ex.id}>
              <button
                type="button"
                onClick={() => go({ name: 'log', exerciseId: ex.id, week })}
                className={cx('flex w-full items-center gap-3 rounded-2xl border bg-panel p-4 text-left active:bg-raised', next ? 'border-line' : 'border-neutral-800 opacity-70')}
              >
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
                <span className="text-3xl text-dim">›</span>
              </button>
            </li>
          );
        })}
      </ul>
      {!complete && (
        <Button
          className="mt-2"
          onClick={() => run(undoable('workout finished, open sets skipped', () => finishDay(full.program.id, dayId, week)))}
        >
          finish workout (skip remaining)
        </Button>
      )}
    </>
  );
}
