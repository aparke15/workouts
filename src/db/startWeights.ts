import { historyKey } from '../domain/library';
import { perSideOf } from '../domain/perSide';
import { isOneOffs } from '../domain/oneOff';
import { recommendStartWeight, type Recommendation } from '../domain/recommend';
import { parseRepRange } from '../domain/repRange';
import type { TemplateLift } from '../domain/templateInfo';
import { loadStatsInput } from './stats';

/**
 * What each lift's start weight could be, going by the last program it was trained in (or the last
 * one-off) in the shown space: the rule the next program uses (recommendStartWeight). By history
 * key, so a lift logged under an alias counts. `lifts` are in the account's unit, and only history
 * in that unit is read: a weight converted from the other one wouldn't be one you can load. Nor does
 * a barbell's total say what goes in each hand, or the other way round, so those don't mix either.
 */
export async function startWeightRecommendations(lifts: Pick<TemplateLift, 'key' | 'repRange' | 'progression' | 'perSide'>[]): Promise<Map<string, Recommendation>> {
  const out = new Map<string, Recommendation>();
  if (lifts.length === 0) return out;
  const { exercises, logs } = await loadStatsInput();
  const keyOf = new Map(exercises.filter((e) => e.metric === 'weight_reps').map((e) => [e.id, { key: historyKey(e.name, e.metric), unit: e.progression.unit, eachHand: perSideOf(e).weight === true }]));
  for (const { key, repRange, progression, perSide } of lifts) {
    const own = logs.filter((l) => {
      const e = keyOf.get(l.exerciseId);
      return l.done && l.actualWeight !== undefined && e?.key === key && e.unit === progression.unit && e.eachHand === (perSide.weight === true);
    });
    const last = own.reduce<(typeof own)[number] | undefined>((a, b) => (a && a.date >= b.date ? a : b), undefined);
    // Weeks only compare within one program, and every one-off is week 1 of the same one.
    const block = last ? own.filter((l) => (isOneOffs(last.programId) ? l.exerciseId === last.exerciseId : l.programId === last.programId)) : [];
    out.set(
      key,
      recommendStartWeight(
        block.map((l) => ({ week: l.week, weight: l.actualWeight, reps: l.actualReps, done: l.done, type: l.type })),
        parseRepRange(repRange),
        progression.increment,
      ),
    );
  }
  return out;
}

/**
 * The weight to start at, if the history says: only when the lift was last done in (or past) the
 * rep range asked for. From heavier, lower-rep work there's no telling, so it's left blank.
 */
export const suggestedWeight = (rec: Recommendation | undefined): number | undefined => (rec?.kind === 'bump' || rec?.kind === 'repeat' ? rec.weight : undefined);
