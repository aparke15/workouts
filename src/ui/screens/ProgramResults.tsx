import { effectiveGoal, goalResult, type GoalResult } from '../../domain/goals';
import type { Exercise } from '../../domain/types';
import { judgedAgainstGoal, typeOf } from '../../domain/setTypes';
import type { FullProgram } from '../../db/repo';
import { usePrograms, useProgram } from '../hooks';
import { Empty, Header } from '../components/ui';
import { cx, fmtNum } from '../format';

/** Sets by how they compared with their goal. Warm-ups and drop sets aren't judged: counted apart. */
type Counts = Record<GoalResult | 'warmup' | 'drop', number>;
const zero = (): Counts => ({ above: 0, at: 0, below: 0, skipped: 0, warmup: 0, drop: 0 });

interface Row {
  ex: Exercise;
  first?: { week: number; weight: number };
  last?: { week: number; weight: number };
  counts: Counts;
}

/** "+ 12 warm-up and 4 drop sets not counted". */
function uncountedText({ warmup, drop }: Counts): string | undefined {
  if (warmup + drop === 0) return undefined;
  const parts = [warmup > 0 && `${warmup} warm-up`, drop > 0 && `${drop} drop`].filter(Boolean).join(' and ');
  return `+ ${parts} set${warmup + drop === 1 ? '' : 's'} not counted`;
}

function countsFor(full: FullProgram, exerciseId?: string): Counts {
  const c = zero();
  const plans = new Map(full.plans.map((p) => [p.id, p]));
  const exercises = new Map([...full.exercises, ...full.archived].map((e) => [e.id, e]));
  for (const l of full.logs) {
    if (exerciseId && l.exerciseId !== exerciseId) continue;
    const plan = plans.get(l.setPlanId);
    const ex = exercises.get(l.exerciseId);
    if (!plan || !ex) continue;
    const type = typeOf(ex, plan, full.plans, l);
    c[type === 'warmup' || type === 'drop' ? type : goalResult(ex.metric, effectiveGoal(plan), l)]++;
  }
  return c;
}

function rowFor(full: FullProgram, ex: Exercise): Row {
  const weighted = full.logs.filter((l) => l.exerciseId === ex.id && l.done && judgedAgainstGoal(l.type) && l.actualWeight !== undefined && l.actualWeight > 0);
  const weeks = [...new Set(weighted.map((l) => l.week))].sort((a, b) => a - b);
  // Top set (heaviest weight) of the first and last logged weeks.
  const at = (week: number | undefined) => (week === undefined ? undefined : { week, weight: Math.max(...weighted.filter((l) => l.week === week).map((l) => l.actualWeight!)) });
  return { ex, first: at(weeks[0]), last: at(weeks[weeks.length - 1]), counts: countsFor(full, ex.id) };
}

function Breakdown({ c, big }: { c: Counts; big?: boolean }) {
  const parts: [string, number, string][] = [
    ['above', c.above, 'text-hit'],
    ['at goal', c.at, 'text-ink'],
    ['below', c.below, 'text-miss'],
    ['skipped', c.skipped, 'text-dim'],
  ];
  return (
    <span className={cx('flex flex-wrap gap-x-3', big ? 'text-base' : 'text-sm')}>
      {parts
        .filter(([, n]) => n > 0 || big)
        .map(([label, n, cls]) => (
          <span key={label} className={cls}>
            <b className="tabular-nums">{n}</b> {label}
          </span>
        ))}
    </span>
  );
}

/** How a program went (so far): every logged set against its goal, and each lift's top-set change. */
export function ProgramResults({ full }: { full: FullProgram }) {
  const days = [...full.days].sort((a, b) => a.order - b.order);
  const total = countsFor(full);
  const logged = total.above + total.at + total.below;
  const notCounted = uncountedText(total);
  return (
    <section className="flex flex-col gap-4">
      <div className="rounded-2xl border border-line bg-panel p-4">
        <div className="text-sm font-semibold uppercase tracking-wide text-dim">
          {logged} of {full.plans.length} sets done
          {logged > 0 && ` · ${Math.round(((total.above + total.at) / logged) * 100)}% at or above goal`}
        </div>
        <div className="mt-2">
          <Breakdown c={total} big />
        </div>
        {notCounted && <div className="mt-1 text-sm text-dim">{notCounted}</div>}
      </div>
      {days.map((d) => {
        const rows = [...full.exercises, ...full.archived.filter((e) => e.deletedAt === undefined)]
          .filter((e, i, all) => e.dayId === d.id && all.findIndex((x) => x.id === e.id) === i)
          .sort((a, b) => a.order - b.order)
          .map((e) => rowFor(full, e));
        if (rows.length === 0) return null;
        return (
          <div key={d.id} className="flex flex-col gap-1">
            <div className="text-sm font-bold text-dim">{d.name}</div>
            <ul className="divide-y divide-line rounded-2xl border border-line bg-panel">
              {rows.map(({ ex, first, last, counts }) => {
                const delta = first && last ? last.weight - first.weight : 0;
                const any = counts.above + counts.at + counts.below + counts.skipped > 0;
                return (
                  <li key={ex.id} className="flex flex-col gap-0.5 px-3 py-2.5">
                    <div className="flex items-baseline gap-2">
                      <span className="min-w-0 flex-1 truncate">{ex.name}</span>
                      {first && last && (
                        <span className="tabular-nums">
                          {fmtNum(first.weight)} → <b>{fmtNum(last.weight)}</b> {ex.progression.unit}
                          {delta !== 0 && <span className={delta > 0 ? 'ml-1 text-hit' : 'ml-1 text-miss'}>{delta > 0 ? `+${fmtNum(delta)}` : fmtNum(delta)}</span>}
                        </span>
                      )}
                    </div>
                    {any ? <Breakdown c={counts} /> : <span className="text-sm text-dim">not logged yet</span>}
                  </li>
                );
              })}
            </ul>
          </div>
        );
      })}
    </section>
  );
}

/** The report screen: works mid-program, after it ends, or for one that's been set aside. */
export function ProgramReport({ programId }: { programId: string }) {
  const entries = usePrograms();
  const full = useProgram(programId);
  if (full === undefined || entries === undefined) return null;
  const isActive = entries.some((e) => e.program.id === programId && e.status === 'active');
  if (!full) {
    return (
      <>
        <Header title="report" back={{ name: 'today' }} />
        <div className="p-4">
          <Empty>this program was removed.</Empty>
        </div>
      </>
    );
  }
  const p = full.program;
  const sub =
    p.endedAt !== undefined
      ? `${p.name} · ended ${new Date(p.endedAt).toLocaleDateString()}`
      : isActive
        ? `${p.name} · in progress, week ${full.currentWeek} of ${p.weeks}`
        : `${p.name} · not active`;
  return (
    <>
      <Header title="report" sub={sub} back={{ name: 'today' }} />
      <main className="p-4">
        <ProgramResults full={full} />
      </main>
    </>
  );
}
