import { useState } from 'react';
import { InsteadOf, SwappedWeeks } from '../swap';
import { similarTo } from '../../domain/library';
import { NameField, Suggestions, useLibrary } from '../components/LibraryPicker';
import { effectiveGoal, isExerciseInWeek, isOverridden, lastActiveWeek } from '../../domain/goals';
import { frozenWeeksFor } from '../../domain/progress';
import type { Exercise, GoalValues, SetPlan, SetType } from '../../domain/types';
import {
  archiveExercise,
  changeSetCount,
  clearGoalOverride,
  removeSet,
  setGoalOverride,
  updateExercise,
  type FullProgram,
  type Scope,
} from '../../db/repo';
import { swap } from '../../db/swap';
import { withUndo } from '../toast';
import { useCanEdit } from '../../sync/status';
import { BottomSheet, Button, Empty, Field, Header, NumberInput } from '../components/ui';
import { cx, fmtGoal, fmtProgression, SET_TYPE_NAMES } from '../format';
import { lastSetFor, plannedType, typeOf } from '../../domain/setTypes';
import { SetTypeBadge } from '../components/SetType';
import { run, useProgram } from '../hooks';
import { go } from '../router';
import { ExerciseForm } from './ExerciseForm';
import { SIDE, perSideOf } from '../../domain/perSide';
import { HistoryButton, HistoryCard, HistorySheet, QuickFills, noteText, useHistories } from '../history';
import { historyFor, quickFills } from '../../domain/history';
import { ExerciseNotes, WorkoutNote } from '../notes';
import { HowToBody, HowToCard } from '../howto';

type Sheet = { kind: 'defaults' } | { kind: 'swap' } | { kind: 'goal'; planId: string } | { kind: 'sets'; delta: 1 | -1 } | null;

export function ExerciseDetail({ programId, exerciseId }: { programId: string; exerciseId: string }) {
  const full = useProgram(programId);
  if (full === undefined) return null;
  const ex = full?.exercises.find((e) => e.id === exerciseId);
  if (!full || !ex) {
    return (
      <>
        <Header title="exercise" back={{ name: 'edit', programId }} />
        <div className="p-4">
          <Empty>this exercise was removed. restore it from the day’s archived list.</Empty>
        </div>
      </>
    );
  }
  return <Detail key={ex.id} full={full} ex={ex} />;
}

function Detail({ full, ex }: { full: FullProgram; ex: Exercise }) {
  const weeks = full.program.weeks;
  const firstWeek = ex.activeFromWeek;
  const lastWeek = lastActiveWeek(ex, weeks);
  const [week, setWeek] = useState(Math.min(Math.max(full.currentWeek, firstWeek), Math.max(firstWeek, lastWeek)));
  const [sheet, setSheet] = useState<Sheet>(null);
  const [history, setHistory] = useState(false);
  const canEdit = useCanEdit();
  const close = () => setSheet(null);
  const lastSet = lastSetFor(ex.metric, ex.lastSet);

  const logs = full.logs.filter((l) => l.exerciseId === ex.id);
  const logged = new Set(logs.map((l) => l.setPlanId));
  const pastWeek = week < full.currentWeek && !full.program.isTemplate;
  const frozen = frozenWeeksFor(ex.id, logs, full.program.isTemplate ? 1 : full.currentWeek).has(week);
  const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week).sort((a, b) => a.setNumber - b.setNumber);
  const goalPlan = sheet?.kind === 'goal' ? plans.find((p) => p.id === sheet.planId) : undefined;
  const day = full.days.find((d) => d.id === ex.dayId);
  const weekNums = Array.from({ length: weeks }, (_, i) => i + 1).filter((w) => isExerciseInWeek(ex, w, weeks));

  return (
    <>
      <Header title={ex.name} sub={day?.name} back={{ name: 'editDay', programId: full.program.id, dayId: ex.dayId }} right={<HistoryButton onClick={() => setHistory(true)} />} />
      <main className="flex flex-col gap-5 p-4">
        <section className="rounded-2xl border border-line bg-panel p-4">
          <div className="text-lg font-bold">
            {ex.defaultSets} × {ex.repRange}
            {perSideOf(ex).amount && SIDE}
            {ex.metric === 'weight_reps' && (ex.startWeight !== undefined ? ` @ ${ex.startWeight} ${ex.progression.unit}${perSideOf(ex).weight ? SIDE : ''}` : ' · no start weight')}
          </div>
          <div className="text-sm text-dim">
            {ex.metric === 'weight_reps' ? fmtProgression(ex.progression) : ex.metric === 'time' ? 'timed' : ex.metric === 'interval' ? 'interval timer' : 'reps only'} · rest {ex.restSeconds}s
            {lastSet && ` · last set ${SET_TYPE_NAMES[lastSet]}`}
          </div>
          <InsteadOf full={full} ex={ex} />
          <SwappedWeeks full={full} ex={ex} />
          {canEdit && (
          <div className={`mt-3 grid gap-2 ${ex.swapOf === undefined ? 'grid-cols-3' : 'grid-cols-2'}`}>
            <Button size="sm" onClick={() => setSheet({ kind: 'defaults' })}>
              edit
            </Button>
            {/* A replacement stands in for one week only: the planned exercise is the one to swap. */}
            {ex.swapOf === undefined && (
              <Button size="sm" onClick={() => setSheet({ kind: 'swap' })}>
                swap
              </Button>
            )}
            <Button
              size="sm"
              variant="danger"
              onClick={() =>
                run(
                  withUndo(`${ex.name} removed`, () => archiveExercise(ex.id)).then(() => go({ name: 'editDay', programId: full.program.id, dayId: ex.dayId }, true)),
                )
              }
            >
              remove
            </Button>
          </div>
          )}
        </section>

        <ExerciseNotes ex={ex} />
        {ex.metric !== 'interval' && <HowToCard name={ex.name} />}

        <div className="min-[1200px]:hidden">
          <HistoryCard focus={{ name: ex.name, metric: ex.metric }} onAll={() => setHistory(true)} />
        </div>

        <section>
          <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">week</div>
          <div className="no-scrollbar flex gap-2 overflow-x-auto pb-1" role="tablist" aria-label="weeks">
            {weekNums.map((w) => (
              <button
                key={w}
                type="button"
                role="tab"
                aria-selected={w === week}
                onClick={() => setWeek(w)}
                className={cx('h-11 min-w-11 shrink-0 rounded-full border px-3 font-bold', w === week ? 'border-ink bg-ink text-on-ink' : 'border-line text-dim', w === full.currentWeek && w !== week && !full.program.isTemplate && 'border-dim')}
              >
                {w}
              </button>
            ))}
          </div>
        </section>

        <section className="flex flex-col gap-2">
          {pastWeek && <div className="text-sm text-dim">🔒 past week: goals are frozen.</div>}
          {!pastWeek && frozen && <div className="text-sm text-dim">logged sets are frozen; open sets can still be edited.</div>}
          {plans.length === 0 && <Empty>no sets in week {week}.</Empty>}
          {plans.map((p) => {
            const isLogged = logged.has(p.id);
            const type = typeOf(ex, p, plans, logs.find((l) => l.setPlanId === p.id));
            // Goals and set counts are for everyone (a client can adjust their own); the rest is the trainer's.
            // An interval set's "goal" is its timer: nothing to adjust per set.
            const editable = !pastWeek && !isLogged && ex.metric !== 'interval';
            return (
              <button
                key={p.id}
                type="button"
                disabled={!editable}
                onClick={() => setSheet({ kind: 'goal', planId: p.id })}
                className="flex items-center gap-3 rounded-2xl border border-line bg-panel p-4 text-left disabled:opacity-60"
              >
                <span className="flex w-20 shrink-0 items-center gap-1.5 text-sm font-bold uppercase text-dim">
                  set {p.setNumber}
                  <SetTypeBadge type={type} />
                </span>
                <span className="flex-1 text-xl font-bold">{fmtGoal(ex, effectiveGoal(p), type === 'amrap')}</span>
                {isOverridden(p) && <span className="rounded-full bg-miss/20 px-2 py-0.5 text-xs font-bold text-miss">{p.override?.propagate ? 'edited →' : 'edited'}</span>}
                {isLogged && <span className="text-sm text-dim">logged</span>}
              </button>
            );
          })}
          {!pastWeek && (
            <div className="grid grid-cols-2 gap-2">
              <Button disabled={plans.filter((p) => !logged.has(p.id)).length === 0} onClick={() => setSheet({ kind: 'sets', delta: -1 })}>
                − remove set
              </Button>
              <Button onClick={() => setSheet({ kind: 'sets', delta: 1 })}>+ add set</Button>
            </div>
          )}
          <WorkoutNote ex={ex} week={week} readOnly />
        </section>
      </main>

      <BottomSheet open={sheet?.kind === 'defaults'} onClose={close} title={`edit ${ex.name}`}>
        <div className="text-sm text-dim">changes apply to week {full.program.isTemplate ? 1 : full.currentWeek} onward. past and logged weeks stay as they were.</div>
        <ExerciseForm
          initial={{ name: ex.name, metric: ex.metric, repRange: ex.repRange, defaultSets: ex.defaultSets, startWeight: ex.startWeight, progression: ex.progression, restSeconds: ex.restSeconds, timer: ex.timer, perSide: ex.perSide, bar: ex.bar, notes: ex.notes, lastSet: ex.lastSet }}
          submitLabel="save"
          onSubmit={(v) => run(updateExercise(ex.id, v).then(close))}
        />
      </BottomSheet>

      <SwapSheet open={sheet?.kind === 'swap'} onClose={close} ex={ex} />

      <BottomSheet open={sheet?.kind === 'sets'} onClose={close} title={sheet?.kind === 'sets' && sheet.delta > 0 ? 'add a set' : 'remove a set'}>
        {(['week', 'future'] as Scope[]).map((scope) => (
          <Button
            key={scope}
            size="lg"
            variant={scope === 'week' ? 'primary' : 'secondary'}
            onClick={() => {
              if (sheet?.kind !== 'sets') return;
              const label = scope === 'week' ? `week ${week} only` : `week ${week} + all future weeks`;
              if (sheet.delta > 0) run(changeSetCount(ex.id, week, 1, scope).then(close));
              else {
                const last = [...plans].reverse().find((p) => !logged.has(p.id));
                if (last) run(withUndo(`set removed (${label})`, () => removeSet(last.id, scope)).then(close));
              }
            }}
          >
            {scope === 'week' ? `week ${week} only` : `week ${week} + all future weeks`}
          </Button>
        ))}
      </BottomSheet>

      {goalPlan && <GoalSheet ex={ex} plan={goalPlan} week={week} planned={plannedType(ex, goalPlan, plans)} onClose={close} />}
      <HistorySheet open={history} onClose={() => setHistory(false)} focus={{ name: ex.name, metric: ex.metric }} />
    </>
  );
}

function GoalSheet({ ex, plan, week, planned, onClose }: { ex: Exercise; plan: SetPlan; week: number; planned?: SetType; onClose: () => void }) {
  const [g, setG] = useState<GoalValues>(effectiveGoal(plan));
  const past = useHistories();
  const h = past && historyFor(past.histories, ex.name, ex.metric);
  const values = (): GoalValues =>
    ex.metric === 'weight_reps' ? { weight: g.weight, reps: g.reps } : ex.metric === 'reps_only' ? { reps: g.reps } : { time: g.time };
  return (
    <BottomSheet open onClose={onClose} title={`set ${plan.setNumber} goal · week ${week}`}>
      <div className="text-sm text-dim">generated: {fmtGoal(ex, { weight: plan.goalWeight, reps: plan.goalReps, time: plan.goalTime })}</div>
      {planned === 'drop' && <div className="text-sm text-dim">a drop set: the logger fills ~80% of the set before.</div>}
      {past && <div className="text-sm text-dim">↺ {noteText(h)}</div>}
      {h && (
        <QuickFills
          label="fill from history"
          fills={quickFills(h, ex.progression.unit)}
          onPick={(f) => setG({ ...g, ...(f.weight !== undefined && { weight: f.weight }), ...(f.reps !== undefined && { reps: f.reps }), ...(f.time !== undefined && { time: f.time }) })}
        />
      )}
      <div className="grid grid-cols-2 gap-3">
        {ex.metric === 'weight_reps' && (
          <Field label={`weight (${ex.progression.unit})`}>
            <NumberInput label="goal weight" className="h-14 text-2xl" value={g.weight} onChange={(weight) => setG({ ...g, weight })} />
          </Field>
        )}
        {ex.metric !== 'time' && (
          <Field label={planned === 'amrap' ? 'reps (at least)' : 'reps'}>
            <NumberInput label="goal reps" className="h-14 text-2xl" value={g.reps} onChange={(reps) => setG({ ...g, reps })} />
          </Field>
        )}
        {ex.metric === 'time' && (
          <Field label="seconds">
            <NumberInput label="goal seconds" className="h-14 text-2xl" value={g.time} onChange={(time) => setG({ ...g, time })} />
          </Field>
        )}
      </div>
      <Button variant="primary" size="lg" onClick={() => run(setGoalOverride(plan.id, values(), 'week').then(onClose))}>
        this week only
      </Button>
      <Button size="lg" onClick={() => run(setGoalOverride(plan.id, values(), 'future').then(onClose))}>
        this week + all future weeks
      </Button>
      {isOverridden(plan) && (
        <Button variant="ghost" onClick={() => run(withUndo('goal reset', () => clearGoalOverride(plan.id)).then(onClose))}>
          reset to generated
        </Button>
      )}
    </BottomSheet>
  );
}

/** Library exercises that work the same main muscle, as swap ideas. */
function SimilarExercises({ name, onPick }: { name: string; onPick: (name: string) => void }) {
  const similar = similarTo(name, useLibrary());
  if (similar.length === 0) return null;
  return (
    <div className="flex flex-col gap-1">
      <span className="text-sm font-semibold uppercase tracking-wide text-dim">similar exercises</span>
      <Suggestions label="similar exercises" entries={similar} onPick={(e) => onPick(e.name)} />
    </div>
  );
}

function SwapSheet({ open, onClose, ex }: { open: boolean; onClose: () => void; ex: Exercise }) {
  const [name, setName] = useState('');
  const [weight, setWeight] = useState<number | undefined>();
  const [viewing, setViewing] = useState<string | null>(null);
  const close = () => {
    setViewing(null);
    onClose();
  };
  return (
    <BottomSheet open={open} onClose={close} title={viewing ? `how to · ${viewing}` : `swap ${ex.name}`}>
      {viewing ? (
        <>
          <button type="button" onClick={() => setViewing(null)} className="flex min-h-11 items-center gap-1 self-start text-sm font-semibold text-dim">
            ‹ back
          </button>
          <HowToBody name={viewing} />
        </>
      ) : (
        <>
          <div className="text-sm text-dim">the new exercise takes this slot from the next unlogged week. history stays under “{ex.name}”.</div>
          <div className="flex flex-col gap-1">
            <span className="text-sm font-semibold uppercase tracking-wide text-dim">new exercise</span>
            <NameField label="new exercise" value={name} onChange={setName} metric={ex.metric} onHowTo={setViewing} />
          </div>
          {!name.trim() && <SimilarExercises name={ex.name} onPick={setName} />}
          {ex.metric === 'weight_reps' && (
            <Field label={`start weight (${ex.progression.unit})`}>
              <NumberInput label="swap start weight" className="h-12 text-lg" placeholder="none" value={weight} onChange={setWeight} />
            </Field>
          )}
          <Button
            variant="primary"
            size="lg"
            disabled={!name.trim()}
            onClick={() =>
              run(
                withUndo(`swapped to ${name.trim()}`, () => swap(ex.id, name, weight)).then((nid) => {
                  go({ name: 'editExercise', programId: ex.programId, exerciseId: nid }, true);
                  close();
                }),
              )
            }
          >
            swap
          </Button>
        </>
      )}
    </BottomSheet>
  );
}
