import { isExerciseInWeek, setCountForWeek } from '../domain/goals';
import { perSideOf, type PerSide } from '../domain/perSide';
import type { KindRows } from '../domain/backup';
import { sortedExercisesFor } from '../domain/progress';
import { deviceVersions, keepDeviceVersions, type DeviceVersion } from './deviceCopy';
import { loadProgram, type FullProgram } from './repo';
import type { BaseRecord, Day, Exercise, Program, SetLog, SetPlan, Unit } from '../domain/types';
import { RESTORED_GOAL, restoredGoalKey, spaceIdentity, type LiftDB, type RecordKind, type Staged } from './db';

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
async function frozenPlans(d: LiftDB, plans: SetPlan[]) {
  const frozen: SetPlan[] = [];
  const programs = new Map<string, FullProgram | undefined>();
  const logged = new Set<string>();
  for (const plan of plans) {
    if (!programs.has(plan.programId)) {
      const full = await loadProgram(plan.programId, d);
      programs.set(plan.programId, full);
      const logs = await d.setLogs.where('programId').equals(plan.programId).toArray();
      for (const log of logs) {
        if (log.deletedAt == null) logged.add(weekKey(log));
      }
    }
    if (plan.week < (programs.get(plan.programId)?.currentWeek ?? 1) || logged.has(weekKey(plan))) {
      frozen.push(plan);
    }
  }
  return { frozen, programs };
}

export type GoalSide = 'local' | 'incoming';
/** A side for each group, or 'copy': keep both versions of every program in a blocked review (see GoalConflict.copies). */
export type GoalChoice = GoalSide[] | 'copy';
export interface GoalGroup {
  program: string;
  exercise: string;
  location: string;
  localSide: PerSide;
  incomingSide: PerSide;
  week: number;
  unit?: Unit;
  incomingUnit?: Unit;
  /** An open week with conflicting manual choices keeps its earned progression. */
  manualOnly?: true;
  sets: { local: SetPlan; incoming: SetPlan }[];
}

const CHANGED = 'goals or training changed. review again before continuing.';

export class GoalConflict extends Error {
  /**
   * `blocked`: why picking sides can't settle it. `copies`: what "keep both copies" would save this
   * phone's version of each program as; without any, it isn't offered.
   */
  constructor(readonly groups: GoalGroup[], readonly blocked?: string, readonly copies: readonly string[] = [], stale = false,
              readonly ordinary?: 'owner' | 'client') {
    super(stale ? CHANGED : ordinary ? 'sync paused. review the conflicting goal to continue.'
      : 'restored goal conflict. review the goals before continuing.');
  }
}

export interface GoalResolution {
  review: GoalConflict;
  sides: GoalChoice;
}

export class GoalsChanged extends Error {
  constructor() {
    super(CHANGED);
  }
}

// Keep the comparison private and ephemeral. A review never authorizes writes
// from UI data. Rebuild it from the writer's own rows, even on a retry.
const revisions = new WeakMap<GoalConflict, string>();

interface Source {
  records: () => KindRows<RecordKind>;
  revision: unknown;
  writable: boolean;
  /** Supplied only by the updated-client rehearsal for unknown or tied edit times. */
  reviewOpen?: ReadonlySet<string>;
  /** This phone's version of the programs under review, where both versions can be kept. */
  versions?: (programs: Iterable<string>) => Promise<DeviceVersion[]>;
}

export async function resolveTraining(d: LiftDB, changed: SetPlan[], source: Source, resolution?: GoalResolution) {
  const { frozen, programs } = await frozenPlans(d, changed);
  const manualOnly = new Set<string>();
  if (source.reviewOpen?.size) {
    const trained = new Set(frozen.map(p => p.id));
    for (const plan of changed) if (!trained.has(plan.id) && source.reviewOpen.has(plan.id)) {
      frozen.push(plan);
      manualOnly.add(plan.id);
    }
  }
  const keep = new Map<string, SetPlan>();
  if (!frozen.length) {
    if (resolution) throw new GoalsChanged();
    return { keep, versions: [] };
  }

  const identity = await spaceIdentity(d);
  const groups = new Map<string, GoalGroup>();
  const localPlans = await d.setPlans.toArray();
  const logs = await d.setLogs.toArray();
  const records = source.records();
  const plans = (records.setPlans ?? []) as SetPlan[];
  const incomingLogs = (records.setLogs ?? []) as SetLog[];
  const structure = [];
  const incoming = new Map(plans.map(p => [p.id, p]));
  const owner = source.writable && identity.role !== 'client';
  let blocked = owner ? undefined : 'only the program owner can change these goals.';
  const unsafe = 'these records no longer match safely, so picking goals could mix two histories.';
  if (incoming.size !== plans.length || new Set(incomingLogs.map(l => l.id)).size !== incomingLogs.length) blocked = unsafe;
  for (const local of frozen) {
    const key = weekKey(local);
    let group = groups.get(key);
    if (!group) {
      const ex = await d.exercises.get(local.exerciseId);
      const other = records.exercises?.find(e => e.id === local.exerciseId) as Exercise | undefined;
      const day = ex && await d.days.get(ex.dayId);
      const otherDay = records.days?.find(r => r.id === day?.id) as Day | undefined;
      const otherProgram = records.programs?.find(r => r.id === local.programId) as Program | undefined;
      const program = await d.programs.get(local.programId);
      structure.push([program, day, ex]);
      if (!ex || !program || ex.deletedAt != null || program.deletedAt != null || ex.programId !== local.programId ||
          !other || other.deletedAt != null || other.programId !== local.programId || other.createdAt !== ex.createdAt ||
          !otherProgram || otherProgram.deletedAt != null || otherProgram.createdAt !== program.createdAt ||
          !day || day.deletedAt != null || !otherDay || otherDay.deletedAt != null || other.dayId !== day.id ||
          otherDay.programId !== program.id || day.programId !== program.id || otherDay.createdAt !== day.createdAt ||
          !isExerciseInWeek(ex, local.week, program.weeks) || !isExerciseInWeek(other, local.week, otherProgram.weeks) ||
          setCountForWeek(ex, local.week) !== setCountForWeek(other, local.week) ||
          other.name !== ex.name || other.metric !== ex.metric || other.progression.unit !== ex.progression.unit) blocked = unsafe;
      const localSide = ex && ex.deletedAt == null ? perSideOf(ex) : {};
      const incomingSide = other && other.deletedAt == null ? perSideOf(other) : {};
      if (!!localSide.weight !== !!incomingSide.weight || !!localSide.amount !== !!incomingSide.amount) {
        blocked ??= 'the per-side settings differ, so the same numbers mean different weights, reps or times.';
      }
      const full = programs.get(local.programId);
      const dayIndex = full?.days.slice().sort((a, b) => a.order - b.order).findIndex(d => d.id === day?.id) ?? -1;
      const position = full && day ? sortedExercisesFor(full, day.id, local.week)
        .findIndex(e => e.id === local.exerciseId) : -1;
      const location = day && dayIndex >= 0 && position >= 0
        ? `day ${dayIndex + 1} (${day.name}) · exercise ${position + 1}` : 'unavailable position';
      group = { program: program?.name ?? 'unknown program', exercise: ex?.name ?? 'unknown exercise',
        ...(manualOnly.has(local.id) ? { manualOnly: true as const } : {}),
        location, localSide, incomingSide,
        week: local.week, unit: ex?.progression?.unit, incomingUnit: other?.progression?.unit, sets: [] };
      groups.set(key, group);
    }
    const row = incoming.get(local.id)!;
    if (row.createdAt !== local.createdAt) blocked = unsafe;
    group.sets.push({ local, incoming: row });
  }
  // A reused or missing sibling, or two versions of one log, cannot
  // safely be settled by picking goals. Never silently mix those histories.
  const ids = new Set(frozen.map(p => p.id));
  const here = new Map(localPlans.map(p => [p.id, p]));
  const slots = new Set<string>();
  const trained = new Set(incomingLogs.filter(l => l.deletedAt == null).map(weekKey));
  for (const p of [...localPlans, ...plans]) {
    if (p.deletedAt != null || !groups.has(weekKey(p))) continue;
    const a = here.get(p.id);
    const b = incoming.get(p.id);
    if (!a || !b || a.deletedAt != null || b.deletedAt != null || JSON.stringify(slot(a)) !== JSON.stringify(slot(b))) {
      blocked = unsafe;
      continue;
    }
    if (!ids.has(p.id)) {
      // A manual-only conflict can have regenerated siblings that remain
      // local under ordinary merge ordering. They are outside this choice.
      const staysLocal = a.updatedAt > b.updatedAt && 'dirty' in a && a.dirty === 1 && !trained.has(weekKey(a));
      if (JSON.stringify(choice(a)) !== JSON.stringify(choice(b)) || (generated(a) !== generated(b) && !staysLocal)) blocked = unsafe;
    }
    const position = JSON.stringify([p === a, weekKey(p), p.setNumber]);
    if (slots.has(position)) blocked = unsafe;
    slots.add(position);
  }
  for (const log of [...logs, ...incomingLogs]) {
    if (log.deletedAt != null || !groups.has(weekKey(log))) continue;
    const plan = here.get(log.setPlanId);
    if (!plan || plan.deletedAt != null || weekKey(plan) !== weekKey(log)) blocked = unsafe;
  }
  const byId = new Map(logs.map(l => [l.id, l]));
  for (const row of incomingLogs) {
    const local = byId.get(row.id);
    if (local && (groups.has(weekKey(local)) || groups.has(weekKey(row))) &&
        Object.keys({ ...local, ...row }).some(k => k !== 'dirty' && local[k as keyof SetLog] !== row[k as keyof SetLog])) blocked = unsafe;
  }

  const list = [...groups.values()];
  for (const group of list) group.sets.sort((a, b) => a.local.setNumber - b.local.setNumber);
  // Someone who can't add programs here can't be offered a copy.
  const versions = blocked && owner ? await source.versions?.(list.map(g => g.sets[0]!.local.programId)) ?? [] : [];
  const revision = JSON.stringify([identity.token, await d.loadingNow(), [...await savedGoals(d)], localPlans, logs, structure, source.revision, list,
    versions, versions.length ? await d.programStates.toArray() : []]);
  const current = resolution && revisions.get(resolution.review) === revision;
  const copy = resolution?.sides === 'copy';
  if (copy && current && versions.length) return { keep, versions };
  if (!resolution || blocked || copy) {
    const review = new GoalConflict(list, blocked, versions.map(v => v.copyName), copy);
    revisions.set(review, revision);
    throw review;
  }
  if (resolution.review.blocked || !current ||
      JSON.stringify(resolution.review.groups) !== JSON.stringify(list) || resolution.sides.length !== list.length) throw new GoalsChanged();
  for (const [i, group] of list.entries()) {
    const side = resolution.sides[i];
    if (side === 'incoming') continue;
    if (side !== 'local') throw new GoalsChanged();
    if (group.manualOnly) continue;
    for (const { local, incoming } of group.sets) {
      const updatedAt = Date.now();
      if (updatedAt <= incoming.updatedAt || updatedAt < local.updatedAt) throw new Error('check the device clock and retry when it is later than both goals.');
      keep.set(local.id, { ...local, updatedAt });
    }
  }
  return { keep, versions: [] };
}

// Regeneration must not undo a decision, e.g. if the incoming structure
// would remove a set. Throw inside the same transaction to retain both sides.
export async function verifyResolution(d: LiftDB, resolution?: GoalResolution, awaitingConfirmation?: ReadonlySet<string>) {
  if (!resolution || resolution.sides === 'copy') return;
  for (const [i, group] of resolution.review.groups.entries()) {
    for (const pair of group.sets) {
      const wanted = pair[resolution.sides[i]!];
      const actual = await d.setPlans.get(wanted.id);
      // A manual decision awaiting the service's acknowledgement still
      // holds the device value. Only an open week may be regenerated.
      const held = awaitingConfirmation?.has(wanted.id);
      if (!actual || actual.deletedAt != null || JSON.stringify(slot(actual)) !== JSON.stringify(slot(wanted)) ||
          (!(held && group.manualOnly) && generated(actual) !== generated(wanted)) ||
          JSON.stringify(choice(actual)) !== JSON.stringify(choice(held ? pair.local : wanted))) throw new GoalsChanged();
    }
  }
}

/** Choose complete server rows inside the first-load writer, without changing timestamps. */
export async function reconcileRestoredGoals(d: LiftDB, staged: Staged[], cursor: string | undefined, writable: boolean,
                                             resolution?: GoalResolution, reviewOpen?: ReadonlySet<string>) {
  const byId = await savedGoals(d);
  if (!byId.size && !resolution && !reviewOpen?.size) return;
  const trained = await incomingWeeks(d, staged.filter(r => r.kind === 'setLogs').map(r => r.data));
  const candidates = staged.filter(r => r.kind === 'setPlans' && (byId.has(r.id) || reviewOpen?.has(r.id)));
  const locals = await d.setPlans.bulkGet(candidates.map(r => r.id));
  const changed: SetPlan[] = [];
  for (const [i, row] of candidates.entries()) {
    const local = locals[i];
    if (!local) continue;
    if (!reviewOpen?.has(row.id) && !preferRestoredGoal(local, row.data as SetPlan, byId.get(row.id), trained)) continue;
    if (row.updated_at !== row.data.updatedAt) throw new Error('inconsistent goal revision during restore');
    changed.push(local);
  }
  const { keep, versions } = await resolveTraining(d, changed, {
    records() {
      const records: KindRows<RecordKind> = {};
      for (const row of staged) (records[row.kind] ??= []).push(row.data);
      return records;
    },
    revision: [cursor, staged], writable, reviewOpen,
    versions: programs => deviceVersions(d, programs, staged),
  }, resolution);
  if (versions.length) await keepDeviceVersions(d, versions, staged);
  // The surrounding syncWrite normally installs clean rows. A deliberate
  // local choice must instead go through the next ordinary push.
  for (const row of keep.values()) await d.recordTable('setPlans').put({ ...row, dirty: 1 });
  await d.settings.where('key').startsWith(RESTORED_GOAL).delete();
  const open = new Set(resolution?.review.groups.filter(g => g.manualOnly).flatMap(g => g.sets.map(s => s.local.id)));
  return new Set(changed.filter(p => !keep.has(p.id) && !open.has(p.id)).map(plan => plan.id));
}
