import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import type { Exercise, ID } from '../../domain/types';
import { SIDE, perSideOf } from '../../domain/perSide';
import { db } from '../../db/db';
import { copyProgram, listSavedTemplates, recommendationsFor, type ExerciseRecommendation } from '../../db/repo';
import { Button, Empty, Field, Header, NumberInput, inputCls } from '../components/ui';
import { cx, fmtNum } from '../format';
import { run, useProgram } from '../hooks';
import { go } from '../router';
import { useCanEdit } from '../../sync/status';

/** Start a new program after `finishedId`, with start weights recommended from what was logged in it. */
export function NextProgram({ finishedId }: { finishedId: string }) {
  const finished = useProgram(finishedId);
  const sources = useLiveQuery(
    async () => {
      const [templates, own] = await Promise.all([listSavedTemplates(), db.programs.get(finishedId)]);
      const ownShown = own && own.deletedAt === undefined && !own.draft && !templates.some((t) => t.id === own.id);
      return ownShown ? [own, ...templates] : templates;
    },
    [finishedId],
  );
  const [sourceId, setSourceId] = useState<ID>(finishedId);
  const canEdit = useCanEdit();
  if (!canEdit) {
    return (
      <>
        <Header title="next program" back={{ name: 'today' }} />
        <div className="p-4">
          <Empty>your trainer sets up your next program.</Empty>
        </div>
      </>
    );
  }
  if (finished === undefined || !sources) return null;
  if (!finished) {
    return (
      <>
        <Header title="next program" back={{ name: 'today' }} />
        <div className="p-4">
          <Empty>that program is gone.</Empty>
        </div>
      </>
    );
  }
  const ordered = [...sources].sort((a, b) => (a.id === finishedId ? -1 : b.id === finishedId ? 1 : a.name.localeCompare(b.name)));
  return (
    <>
      <Header title="next program" sub={`after ${finished.program.name}`} back={{ name: 'today' }} />
      <main className="flex flex-col gap-5 p-4">
        <Field label="start from">
          <div className="flex flex-col gap-2" role="radiogroup" aria-label="start from">
            {ordered.map((p) => (
              <button
                key={p.id}
                type="button"
                role="radio"
                aria-checked={p.id === sourceId}
                onClick={() => setSourceId(p.id)}
                className={cx('rounded-xl border p-3 text-left', p.id === sourceId ? 'border-ink bg-raised' : 'border-line')}
              >
                <span className="block font-bold">{p.id === finishedId ? 'repeat this program' : p.name}</span>
                <span className="text-sm text-dim">{p.id === finishedId ? 'same days and exercises' : 'template'} · {p.weeks} weeks</span>
              </button>
            ))}
          </div>
        </Field>
        <Plan key={sourceId} sourceId={sourceId} finishedId={finishedId} defaultName={`${finished.program.name} (next)`} />
      </main>
    </>
  );
}

/** Why there's no suggestion, and what the start weight is instead. */
function noSuggestion(ex: Exercise, excluded: boolean): string {
  const keeping = ex.startWeight !== undefined ? `keeping ${fmtNum(ex.startWeight)}` : undefined;
  if (excluded) return keeping ?? 'no weight yet. type one or leave it blank';
  return keeping ? `no history · ${keeping}` : 'no history';
}

/** Which sets of the finished program weren't used, because they were counted differently from `ex`. */
function leftOut(ex: Exercise, excluded: NonNullable<ExerciseRecommendation['excluded']>): string {
  const side = perSideOf(ex);
  const how = [
    ...(excluded !== 'amount' ? [side.weight ? 'total weight' : 'weight per side'] : []),
    ...(excluded !== 'weight' ? [side.amount ? 'total reps' : 'reps per side'] : []),
  ];
  return `left out sets logged with ${how.join(' or ')}`;
}

function Plan({ sourceId, finishedId, defaultName }: { sourceId: ID; finishedId: ID; defaultName: string }) {
  const recs = useLiveQuery(() => recommendationsFor(sourceId, finishedId), [sourceId, finishedId]);
  const source = useProgram(sourceId);
  const [name, setName] = useState(defaultName);
  const [weights, setWeights] = useState<Record<ID, number | undefined> | null>(null);
  if (!recs || !source) return null;
  const w = weights ?? Object.fromEntries(recs.map((r) => [r.exercise.id, r.rec.weight ?? r.exercise.startWeight]));
  const dayName = new Map(source.days.map((d) => [d.id, d.name]));
  const groups: [string, ExerciseRecommendation[]][] = [];
  for (const r of recs) {
    const day = dayName.get(r.exercise.dayId) ?? '';
    const g = groups.find(([d]) => d === day);
    if (g) g[1].push(r);
    else groups.push([day, [r]]);
  }
  const start = async () => {
    const id = await copyProgram(sourceId, { name: name.trim(), isTemplate: false, startWeights: w, draft: true });
    go({ name: 'edit', programId: id });
  };

  return (
    <>
      <Field label="name">
        <input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} />
      </Field>
      <section className="flex flex-col gap-4">
        <div>
          <div className="text-sm font-semibold uppercase tracking-wide text-dim">start weights</div>
          <div className="text-sm text-dim">recommended from the last week each lift was logged. tap a number to change it.</div>
        </div>
        {recs.length === 0 && <Empty>no weighted exercises in this program.</Empty>}
        {groups.map(([day, rs]) => (
          <div key={day} className="flex flex-col gap-2">
            <div className="text-sm font-bold text-dim">{day}</div>
            {rs.map(({ exercise: ex, rec, converted, excluded }) => (
              <div key={ex.id} className="flex items-center gap-3 rounded-2xl border border-line bg-panel p-3">
                <div className="min-w-0 flex-1">
                  <div className="truncate font-bold">{ex.name}</div>
                  <div className={cx('text-sm', rec.kind === 'bump' ? 'text-hit' : rec.kind === 'back_off' ? 'text-miss' : 'text-dim')}>
                    {rec.kind === 'none' ? noSuggestion(ex, excluded !== undefined) : rec.reason}
                  </div>
                  {rec.lastWeek && <div className="truncate text-xs text-dim">{rec.lastWeek}</div>}
                  {converted && <div className="text-xs text-dim">history converted to {ex.progression.unit}</div>}
                  {excluded && <div className="text-xs text-dim">{leftOut(ex, excluded)}</div>}
                </div>
                <NumberInput
                  label={`${ex.name} start weight`}
                  className="h-12 w-20 shrink-0 text-lg"
                  placeholder="—"
                  value={w[ex.id]}
                  onChange={(v) => setWeights({ ...w, [ex.id]: v })}
                />
                <span className="text-sm text-dim">
                  {ex.progression.unit}
                  {perSideOf(ex).weight && SIDE}
                </span>
              </div>
            ))}
          </div>
        ))}
      </section>
      <Button variant="primary" size="lg" disabled={!name.trim()} onClick={() => run(start())}>
        next: edit program
      </Button>
    </>
  );
}
