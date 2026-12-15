import type { SetPlan } from '../domain/types';
import type { LiftDB, Staged } from './db';

// These settings are local to the space. Never add them to a plan or portable file.
export const RESTORED_GOAL = 'restore.goal:';
export const restoredGoalKey = (id: string) => RESTORED_GOAL + id;

const slot = (p: SetPlan) => [p.programId, p.exerciseId, p.week, p.setNumber, p.createdAt];
const choice = (p: SetPlan) => p.override && [p.override.weight, p.override.reps, p.override.time, p.override.propagate];

interface Baseline {
  slot: ReturnType<typeof slot>;
  choice?: ReturnType<typeof choice>;
  at: number;
}

export function baseline(p: SetPlan) {
  return {
    key: restoredGoalKey(p.id),
    value: JSON.stringify({ slot: slot(p), choice: choice(p), at: p.updatedAt } satisfies Baseline),
  };
}

/**
 * Only during first-load settlement, before mergeAll, in its syncWrite transaction.
 * A generated timestamp must not defeat a newer manual decision. Rewind only
 * the comparison timestamp for a matching slot. The normal merge then installs
 * the entire server record and settlement regenerates open goals from merged logs.
 */
export async function reconcileRestoredGoals(d: LiftDB, staged: Staged[]) {
  const saved = await d.settings.where('key').startsWith(RESTORED_GOAL).toArray();
  const changed = new Map<string, SetPlan[]>();
  if (!saved.length) return changed;
  const byId = new Map(saved.map(s => [s.key.slice(RESTORED_GOAL.length), JSON.parse(s.value) as Baseline]));
  const candidates = staged.filter(r => r.kind === 'setPlans' && byId.has(r.id));
  const locals = await d.setPlans.bulkGet(candidates.map(r => r.id));
  for (const [i, row] of candidates.entries()) {
    const local = locals[i];
    const incoming = row.data as SetPlan;
    const original = byId.get(row.id)!;
    if (!local || local.deletedAt != null || incoming.deletedAt != null) continue;
    if (row.updated_at !== incoming.updatedAt) throw new Error('inconsistent goal revision during restore');
    if (incoming.updatedAt <= original.at) continue;
    if (JSON.stringify(slot(local)) !== JSON.stringify(original.slot) ||
        JSON.stringify(slot(incoming)) !== JSON.stringify(original.slot)) continue;
    if (JSON.stringify(choice(local)) !== JSON.stringify(original.choice) ||
        JSON.stringify(choice(incoming)) === JSON.stringify(original.choice)) continue;
    const plans = changed.get(local.programId) ?? [];
    plans.push(local);
    changed.set(local.programId, plans);
    if (local.updatedAt >= incoming.updatedAt) await d.setPlans.update(row.id, { updatedAt: original.at });
  }
  await d.settings.where('key').startsWith(RESTORED_GOAL).delete();
  return changed;
}
