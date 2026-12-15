import { loadProgram } from './repo';
import type { BaseRecord, SetLog, SetPlan } from '../domain/types';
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

const weekKey = (row: SetPlan | SetLog) => JSON.stringify([row.programId, row.exerciseId, row.week]);
const generated = (p: SetPlan) => JSON.stringify([p.goalWeight, p.goalReps, p.goalTime]);

// A live incoming log freezes every set of this exercise in this week.
// A newer local deletion must not resurrect a training constraint.
export function trainedWeeks(logs: BaseRecord[], local: (id: string) => BaseRecord | undefined) {
  const weeks = new Set<string>();
  for (const log of logs) {
    const here = local(log.id);
    if (log.deletedAt == null && (!here || here.updatedAt < log.updatedAt)) weeks.add(weekKey(log as SetLog));
  }
  return weeks;
}

export async function incomingWeeks(d: LiftDB, logs: BaseRecord[]) {
  const here = await d.setLogs.bulkGet(logs.map(log => log.id));
  const byId = new Map(here.map(log => [log?.id, log]));
  return trainedWeeks(logs, id => byId.get(id));
}

// Ordinary edits retire the baseline. A generated timestamp alone cannot
// supersede a newer choice or change goals from a trained incoming week.
export function preferRestoredGoal(local: SetPlan, incoming: SetPlan, saved: string | undefined, trained: Set<string>): boolean {
  if (!saved || local.deletedAt != null || incoming.deletedAt != null) return false;
  const original: Baseline = JSON.parse(saved);
  if (incoming.updatedAt < original.at || incoming.createdAt < local.createdAt) return false;
  if (JSON.stringify(slot(local)) !== JSON.stringify(original.slot)) return false;
  if (incoming.programId !== local.programId || incoming.exerciseId !== local.exerciseId ||
      incoming.week !== local.week || incoming.setNumber !== local.setNumber) return false;
  const prior = JSON.stringify(original.choice);
  if (JSON.stringify(choice(local)) !== prior) return false;
  if (JSON.stringify(choice(incoming)) !== prior) return incoming.updatedAt > original.at;
  return trained.has(weekKey(local)) && generated(local) !== generated(incoming);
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
        if (log.deletedAt == null) logged.add(weekKey(log));
      }
    }
    if (plan.week < weeks.get(plan.programId)! || logged.has(weekKey(plan))) {
      throw new Error(`restored goal conflict in week ${plan.week}, set ${plan.setNumber}. review the goal before syncing.`);
    }
  }
}

/** Choose complete server rows inside the first-load writer, without changing timestamps. */
export async function reconcileRestoredGoals(d: LiftDB, staged: Staged[]) {
  const byId = await savedGoals(d);
  if (!byId.size) return;
  const trained = await incomingWeeks(d, staged.filter(r => r.kind === 'setLogs').map(r => r.data));
  const candidates = staged.filter(r => r.kind === 'setPlans' && byId.has(r.id));
  const locals = await d.setPlans.bulkGet(candidates.map(r => r.id));
  const changed: SetPlan[] = [];
  for (const [i, row] of candidates.entries()) {
    const local = locals[i];
    if (!local) continue;
    if (!preferRestoredGoal(local, row.data as SetPlan, byId.get(row.id), trained)) continue;
    if (row.updated_at !== row.data.updatedAt) throw new Error('inconsistent goal revision during restore');
    changed.push(local);
  }
  await checkLocalTraining(d, changed);
  await d.settings.where('key').startsWith(RESTORED_GOAL).delete();
  return new Set(changed.map(plan => plan.id));
}
