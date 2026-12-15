import { useState } from 'react';
import { SwappedWeeks } from '../swap';
import type { DayType } from '../../domain/types';
import { programType } from '../../domain/programState';
import { addExercise, deleteDay, reorder, restoreExercise, setSupersetWithNext, updateDay } from '../../db/repo';
import { isLinkedToNext, supersetLabels } from '../../domain/superset';
import { withUndo } from '../toast';
import { useCanEdit } from '../../sync/status';
import { BottomSheet, Button, Empty, Field, Header, ReorderList, Segmented, inputCls } from '../components/ui';
import { cx, fmtProgression } from '../format';
import { SIDE, perSideOf } from '../../domain/perSide';
import { run, useAccountSettings, useProgram } from '../hooks';
import { go } from '../router';
import { ExerciseForm, blankExercise } from './ExerciseForm';
import { HistoryButton, HistorySheet, noteText, useHistories } from '../history';
import { historyFor } from '../../domain/history';

export function DayEditor({ programId, dayId }: { programId: string; dayId: string }) {
  const full = useProgram(programId);
  const unit = useAccountSettings()?.unit;
  const [adding, setAdding] = useState(false);
  const [history, setHistory] = useState(false);
  const canEdit = useCanEdit();
  const past = useHistories();
  if (full === undefined) return null;
  const day = full?.days.find((d) => d.id === dayId);
  if (!full || !day) {
    return (
      <>
        <Header title="day" back={{ name: 'edit', programId }} />
        <div className="p-4">
          <Empty>this day was removed.</Empty>
        </div>
      </>
    );
  }
  // A quick swap is one workout's, not the program's: it shows under the exercise it stood in for.
  const exercises = full.exercises.filter((e) => e.dayId === dayId && !e.replacedById && !e.swapOf).sort((a, b) => a.order - b.order);
  const archived = full.archived.filter((e) => e.dayId === dayId);
  const names = new Map(full.exercises.map((e) => [e.id, e.name]));
  const labels = supersetLabels(exercises);

  return (
    <>
      <Header title={day.name} sub={full.program.name} back={{ name: 'edit', programId }} right={<HistoryButton onClick={() => setHistory(true)} />} />
      <main className="flex flex-col gap-5 p-4">
        {canEdit && (
        <div className="flex flex-col gap-3">
          <Field label="name">
            <input key={day.id} className={inputCls} defaultValue={day.name} onBlur={(e) => e.target.value.trim() && e.target.value !== day.name && run(updateDay(day.id, { name: e.target.value.trim() }))} />
          </Field>
          {programType(full.program) !== 'mobility' && (
            <Field label="type">
              <Segmented<DayType>
                label="type"
                value={day.type}
                onChange={(type) => run(updateDay(day.id, { type }))}
                options={[
                  { value: 'strength', label: 'strength' },
                  { value: 'cardio', label: 'cardio' },
                ]}
              />
            </Field>
          )}
        </div>
        )}

        <section>
          <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">exercises</div>
          {exercises.length === 0 && <Empty>{day.notes || 'no exercises yet.'}</Empty>}
          <ReorderList
            items={exercises}
            locked={!canEdit}
            onReorder={(ids) => run(reorder('exercises', ids))}
            render={(e) => {
              const i = exercises.indexOf(e);
              const next = exercises[i + 1];
              const linked = isLinkedToNext(exercises, i);
              const label = labels.get(e.id);
              return (
              <>
              <button type="button" className="flex w-full items-center gap-2 py-4 pr-4 text-left" onClick={() => go({ name: 'editExercise', programId, exerciseId: e.id })}>
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-lg font-bold">
                    {label && <span className="mr-1 rounded-md bg-raised px-1.5 py-0.5 text-sm text-dim">{label}</span>}{label && ' '}
                    {e.name}
                  </span>
                  <span className="block truncate text-sm text-dim">
                    {e.defaultSets} × {e.repRange}
                    {perSideOf(e).amount && SIDE}
                    {e.metric === 'weight_reps' && ` · ${e.startWeight !== undefined ? `@${e.startWeight} ${e.progression.unit}${perSideOf(e).weight ? SIDE : ''}` : 'no weight'} · ${fmtProgression(e.progression)}`}
                    {e.activeFromWeek > 1 && ` · from wk ${e.activeFromWeek}`}
                  </span>
                  {past && (() => {
                    const h = historyFor(past.histories, e.name, e.metric);
                    return <span className={cx('block truncate text-sm', h ? 'text-dim' : 'text-faint')}>↺ {noteText(h)}</span>;
                  })()}
                  <SwappedWeeks full={full} ex={e} />
                </span>
                <span className="text-2xl text-dim">›</span>
              </button>
              {canEdit && next && (
                <button
                  type="button"
                  aria-pressed={linked}
                  aria-label={`superset with ${next.name}`}
                  onClick={() => run(setSupersetWithNext(e.id, !linked))}
                  className={cx('mb-3 rounded-lg border px-2.5 py-1 text-sm font-semibold', linked ? 'border-ink text-ink' : 'border-line text-dim')}
                >
                  {linked ? `⛓ superset with ${next.name}` : `+ superset with ${next.name}`}
                </button>
              )}
              </>
              );
            }}
          />
          {canEdit && (
            <Button className="mt-3 w-full" onClick={() => setAdding(true)}>
              + add exercise
            </Button>
          )}
        </section>

        {archived.length > 0 && (
          <section>
            <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">archived</div>
            <ul className="flex flex-col gap-2">
              {archived.map((e) => (
                <li key={e.id} className="flex items-center gap-2 rounded-2xl border border-line p-3">
                  <span className="flex-1">
                    <span className="block font-semibold">{e.name}</span>
                    <span className="text-sm text-dim">
                      {e.replacedById ? `swapped for ${names.get(e.replacedById) ?? 'another exercise'} after week ${e.activeUntilWeek ?? '?'}` : 'removed · history kept'}
                    </span>
                  </span>
                  {canEdit && e.deletedAt !== undefined && (
                    <Button size="sm" onClick={() => run(restoreExercise(e.id))}>
                      restore
                    </Button>
                  )}
                </li>
              ))}
            </ul>
          </section>
        )}

        {canEdit && <Button
          variant="danger"
          onClick={() =>
            run(
              withUndo(`${day.name} removed`, () => deleteDay(day.id)).then(() => go({ name: 'edit', programId }, true)),
            )
          }
        >
          remove day
        </Button>}
      </main>

      <HistorySheet open={history} onClose={() => setHistory(false)} />

      <BottomSheet open={adding} onClose={() => setAdding(false)} title="add exercise">
        <ExerciseForm
          initial={blankExercise(unit)}
          submitLabel="add exercise"
          offerShare
          onSubmit={(v) => run(addExercise(day.id, v).then(() => setAdding(false)))}
        />
      </BottomSheet>
    </>
  );
}
