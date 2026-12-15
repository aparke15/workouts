import { loadProgram } from './repo';
import type { SetPlan } from '../domain/types';
import { RESTORED_GOAL, restoredGoalKey, type LiftDB, type Staged } from './db';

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

// An untouched restored slot may meet a newer incarnation at the same
// logical position. Never transfer intent across programs or exercises.
export function newerChoice(local: SetPlan, incoming: SetPlan, saved?: string): number | undefined {
  if (!saved || local.deletedAt != null || incoming.deletedAt != null) return;
  const original: Baseline = JSON.parse(saved);
  if (incoming.updatedAt <= original.at || incoming.createdAt < local.createdAt) return;
  if (JSON.stringify(slot(local)) !== JSON.stringify(original.slot)) return;
  if (incoming.programId !== local.programId || incoming.exerciseId !== local.exerciseId ||
      incoming.week !== local.week || incoming.setNumber !== local.setNumber) return;
  if (JSON.stringify(choice(local)) !== JSON.stringify(original.choice) ||
      JSON.stringify(choice(incoming)) === JSON.stringify(original.choice)) return;
  return original.at;
}

export async function savedGoals(d: LiftDB) {
  const saved = await d.settings.where('key').startsWith(RESTORED_GOAL).toArray();
  return new Map(saved.map(s => [s.key.slice(RESTORED_GOAL.length), s.value]));
}

// Compare before installing any incoming logs or program changes. Even an
// archived exercise can have live local logs that no longer appear in the UI.
export async function checkLocalTraining(d: LiftDB, plans: SetPlan[]) {
  const weeks = new Map<string, number>();
  const logged = new Set<string>();
  for (const plan of plans) {
    if (!weeks.has(plan.programId)) {
      const full = await loadProgram(plan.programId, d);
      weeks.set(plan.programId, full?.currentWeek ?? 1);
      const logs = await d.setLogs.where('programId').equals(plan.programId).toArray();
      for (const log of logs) {
        if (log.deletedAt == null) logged.add(JSON.stringify([log.programId, log.exerciseId, log.week]));
      }
    }
    if (plan.week < weeks.get(plan.programId)! || logged.has(JSON.stringify([plan.programId, plan.exerciseId, plan.week]))) {
      throw new Error(`restored goal conflict in week ${plan.week}, set ${plan.setNumber}. review the goal before syncing.`);
    }
  }
}

/** Rewind comparison timestamps only within the writer that immediately
 * installs the complete newer server rows and regenerates open goals. */
export async function reconcileRestoredGoals(d: LiftDB, staged: Staged[]) {
  const byId = await savedGoals(d);
  if (!byId.size) return;
  const candidates = staged.filter(r => r.kind === 'setPlans' && byId.has(r.id));
  const locals = await d.setPlans.bulkGet(candidates.map(r => r.id));
  const changed: SetPlan[] = [];
  for (const [i, row] of candidates.entries()) {
    const local = locals[i];
    if (!local) continue;
    const at = newerChoice(local, row.data as SetPlan, byId.get(row.id));
    if (at === undefined) continue;
    if (row.updated_at !== row.data.updatedAt) throw new Error('inconsistent goal revision during restore');
    changed.push(local);
    if (local.updatedAt >= row.updated_at) await d.setPlans.update(row.id, { updatedAt: at });
  }
  await checkLocalTraining(d, changed);
  await d.settings.where('key').startsWith(RESTORED_GOAL).delete();
}
