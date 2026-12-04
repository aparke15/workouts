import { historyKey } from './library';
import { convert, recordsOf, type ExerciseHistory } from './stats';
import type { Metric, Unit } from './types';

/*
 * An exercise's history, put to use while writing a program: what was done last and the best
 * ever, as starting points for a weight or a goal. Pure; histories come from buildHistories.
 */

/** The history logged under this name (and way of logging), if any. */
export const historyFor = (histories: Map<string, ExerciseHistory>, name: string, metric: Metric): ExerciseHistory | undefined =>
  name.trim() ? histories.get(historyKey(name, metric)) : undefined;

/** A weight in another unit, rounded to what a gym has: whole pounds, half kilos. */
export function weightIn(weight: number, from: Unit, to: Unit): number {
  if (from === to) return weight;
  const w = convert(weight, from, to);
  return to === 'kg' ? Math.round(w * 2) / 2 : Math.round(w);
}

export interface QuickFill {
  /** "last 185 × 5", "best 205 × 3". */
  label: string;
  weight?: number;
  reps?: number;
  time?: number;
}

/**
 * Starting points from history, in `unit`: the top set of the last session and the heaviest
 * set ever (if it's a different one); reps or time for exercises without weight.
 */
export function quickFills(h: ExerciseHistory, unit: Unit): QuickFill[] {
  const last = h.sessions[h.sessions.length - 1];
  if (!last) return [];
  const r = recordsOf(h);
  const fmt = (w: number) => `${Number.isInteger(w) ? w : w.toFixed(1)}`;
  if (h.metric === 'weight_reps') {
    const out: QuickFill[] = [];
    if (last.top) {
      const weight = weightIn(last.top.weight, h.unit, unit);
      out.push({ label: `last ${fmt(weight)} × ${last.top.reps}`, weight, reps: last.top.reps });
    }
    if (r.heaviest && (r.heaviest.weight !== last.top?.weight || r.heaviest.reps !== last.top?.reps)) {
      const weight = weightIn(r.heaviest.weight, h.unit, unit);
      out.push({ label: `best ${fmt(weight)} × ${r.heaviest.reps}`, weight, reps: r.heaviest.reps });
    }
    return out;
  }
  if (h.metric === 'reps_only') {
    const out: QuickFill[] = [];
    if (last.mostReps !== undefined) out.push({ label: `last ${last.mostReps} reps`, reps: last.mostReps });
    if (r.mostReps && r.mostReps.reps !== last.mostReps) out.push({ label: `best ${r.mostReps.reps} reps`, reps: r.mostReps.reps });
    return out;
  }
  if (h.metric === 'time') {
    const out: QuickFill[] = [];
    if (last.longest !== undefined) out.push({ label: `last ${last.longest}s`, time: last.longest });
    if (r.longest && r.longest.seconds !== last.longest) out.push({ label: `best ${r.longest.seconds}s`, time: r.longest.seconds });
    return out;
  }
  return [];
}

/** Histories whose name contains what's typed, most recently trained first. */
export function searchHistories(histories: Iterable<ExerciseHistory>, query: string, limit = Infinity): ExerciseHistory[] {
  const q = query.trim().toLowerCase().replace(/\s+/g, ' ');
  const lastDate = (h: ExerciseHistory) => h.sessions[h.sessions.length - 1]?.date ?? 0;
  return [...histories]
    .filter((h) => !q || h.name.toLowerCase().includes(q) || h.key.includes(q))
    .sort((a, b) => lastDate(b) - lastDate(a))
    .slice(0, limit);
}
