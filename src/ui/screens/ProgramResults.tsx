import type { Exercise } from '../../domain/types';
import type { FullProgram } from '../../db/repo';
import { fmtNum } from '../format';

interface Row {
  ex: Exercise;
  first?: { week: number; weight: number };
  last?: { week: number; weight: number };
  logged: number;
}

function rowFor(full: FullProgram, ex: Exercise): Row {
  const logs = full.logs.filter((l) => l.exerciseId === ex.id && l.done);
  const weighted = logs.filter((l) => l.actualWeight !== undefined && l.actualWeight > 0);
  const weeks = [...new Set(weighted.map((l) => l.week))].sort((a, b) => a - b);
  // Top set (heaviest weight) of the first and last logged weeks.
  const at = (week: number | undefined) =>
    week === undefined ? undefined : { week, weight: Math.max(...weighted.filter((l) => l.week === week).map((l) => l.actualWeight!)) };
  return { ex, first: at(weeks[0]), last: at(weeks[weeks.length - 1]), logged: logs.length };
}

/** What changed over a program: top-set weight in the first vs last logged week, per lift. */
export function ProgramResults({ full }: { full: FullProgram }) {
  const days = [...full.days].sort((a, b) => a.order - b.order);
  const totalPlanned = full.plans.length;
  const totalLogged = full.logs.filter((l) => l.done).length;
  return (
    <section className="flex flex-col gap-4">
      <div className="text-sm font-semibold uppercase tracking-wide text-dim">
        results · {totalLogged} of {totalPlanned} sets logged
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
              {rows.map(({ ex, first, last, logged }) => {
                const delta = first && last ? last.weight - first.weight : 0;
                return (
                  <li key={ex.id} className="flex items-baseline gap-2 px-3 py-2.5">
                    <span className="min-w-0 flex-1 truncate">{ex.name}</span>
                    {first && last ? (
                      <span className="tabular-nums">
                        {fmtNum(first.weight)} → <b>{fmtNum(last.weight)}</b> {ex.progression.unit}
                        {delta !== 0 && <span className={delta > 0 ? 'ml-1 text-hit' : 'ml-1 text-miss'}>{delta > 0 ? `+${fmtNum(delta)}` : fmtNum(delta)}</span>}
                      </span>
                    ) : (
                      <span className="text-sm text-dim">{logged ? `${logged} sets` : 'not logged'}</span>
                    )}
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
