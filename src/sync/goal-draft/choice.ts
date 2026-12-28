// #111 proof of concept. Only imported by synthetic tests.
import { same } from '../replicator';
import { db } from '../../db/db';
import { clearGoalOverride, setGoalOverride, tx } from '../../db/repo';
import { undoable } from '../../db/undo';
import type { GoalOverride, SetPlan } from '../../domain/types';

// Zero denotes a new automatic slot. Absence is legacy data, NOT updatedAt.
export type Plan = SetPlan & { overrideAt?: number };
export type Pair = { local: Plan; remote: Plan; rev: number };
export type Review = Pair & { space: string; account: string; destination: string };
export type Binding = { program: number; exercise: number; day: number; role: 'client' | 'trainer' };
export type Decision = Pair & { side: 'local' | 'remote'; binding?: Binding };

export class ReviewNeeded extends Error {
  constructor(readonly pair: Pair) { super('review manual goal'); }
}

export function sameChoice(a: Plan, b: Plan): boolean {
  // Compare the payload on the wire, including any future override fields.
  return same(a.override ?? null, b.override ?? null);
}

export const version = (plan: Plan) => {
  const at = plan.overrideAt;
  if (at === undefined) return -1;
  if (!Number.isSafeInteger(at) || at < 0 || (at === 0 && plan.override)) throw new Error('invalid override time');
  return at;
};

export function withChoice(base: Plan, source: Plan): Plan {
  const next = { ...base };
  if (source.override) next.override = source.override;
  else delete next.override;
  if (source.overrideAt !== undefined) next.overrideAt = source.overrideAt;
  else delete next.overrideAt;
  return next;
}

// The normal row rule still owns the generated goal and structural changes.
// Even if the chosen manual value is already ours, the remote may not have it.
export function combine(pair: Pair, keepLocalRow: boolean): Plan {
  const { local, remote } = pair;
  const base = keepLocalRow ? local : remote;
  if (local.deletedAt != null || remote.deletedAt != null || local.id !== remote.id ||
      local.programId !== remote.programId || local.exerciseId !== remote.exerciseId ||
      local.week !== remote.week || local.setNumber !== remote.setNumber || local.createdAt !== remote.createdAt) return base;
  const a = version(local), b = version(remote);
  if (!sameChoice(local, remote) && (a < 0 || b < 0 || a === b)) throw new ReviewNeeded(pair);
  return withChoice(base, a > b ? local : remote);
}

export function explicit(plan: Plan, value: GoalOverride | undefined, time: number): Plan {
  const stamp = Math.max(time, version(plan) + 1);
  if (!Number.isSafeInteger(stamp) || stamp < 1) throw new Error('invalid override time');
  return withChoice({ ...plan, updatedAt: Math.max(time, plan.updatedAt) }, { ...plan, override: value, overrideAt: stamp });
}

// Repository writes use the device clock, which may trail a synced row.
// Advance the manual clock without moving the generated row backwards.
function restamp(before: Plan, after: Plan): Plan {
  const row = withChoice({ ...after, updatedAt: Math.max(before.updatedAt, after.updatedAt) }, before);
  return explicit(row, after.override, Date.now());
}

// Exercise the repository's real propagation, frozen-week, and undo rules.
// A future edit also stamps later manual choices it explicitly clears.
export async function edit(id: string, choice: GoalOverride | undefined) {
  const { value: stamped, undo } = await undoable(async () => {
    const plan = await db.setPlans.get(id);
    if (!plan) throw new Error('missing set');
    const candidates: Plan[] = choice?.propagate
      ? await db.setPlans.where('exerciseId').equals(plan.exerciseId).toArray()
      : [plan];
    if (choice) await setGoalOverride(id, choice, choice.propagate ? 'future' : 'week');
    else await clearGoalOverride(id);
    const changed: Plan[] = [];
    for (const before of candidates) {
      const after = await db.setPlans.get(before.id);
      if (!after || (before.id !== id && sameChoice(before, after))) continue;
      const next = restamp(before, after);
      await db.setPlans.put(next);
      changed.push(next);
    }
    return changed;
  });
  let used = false;
  return () => tx(async () => {
    if (used) return;
    used = true;
    // The repository checks the space, plans and logs before restoring.
    await undo();
    for (const sent of stamped) {
      const restored = await db.setPlans.get(sent.id);
      if (restored) await db.setPlans.put(restamp(sent, restored));
    }
  });
}
