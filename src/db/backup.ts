import { planRestore, type RestorePlan } from '../domain/backup';
import { ALL_KINDS, RECORD_KINDS, programOf, type Kind, type RecordKind } from '../domain/kinds';
import { baseline, checkLocalTraining, incomingWeeks, preferRestoredGoal, savedGoals, trainedWeeks } from './restoredGoals';
import type { BaseRecord, ID, SetPlan } from '../domain/types';
import { SpaceChanged, spaceIdentity, SpaceLoadingError, TABLES, db, getSetting, setSetting, type LiftDB } from './db';
import { regenerate, tx } from './repo';

/*
 * Backups on this phone (see docs/specs/phase-24-data-safety.md). The settings here are about
 * this phone's storage, so they're phone settings (spaceLifecycle.ts SETTINGS): never synced,
 * and kept through a sign-out. A backup made on another device doesn't protect this one.
 */

/** Every backup setting starts with this. */
export const BACKUP_PREFIX = 'backup.';
/** When this phone last saved a backup file (epoch ms). */
export const LAST_EXPORT = `${BACKUP_PREFIX}lastExportAt`;
/** Until when "later" hides the backup nudge (epoch ms). */
export const SNOOZED_UNTIL = `${BACKUP_PREFIX}snoozedUntil`;

const num = (v: string | undefined): number | undefined => {
  const n = Number(v);
  return v !== undefined && Number.isFinite(n) && n > 0 ? n : undefined;
};

export const lastExportAt = async (d: LiftDB = db): Promise<number | undefined> => num(await getSetting(LAST_EXPORT, d));

export const snoozedUntil = async (d: LiftDB = db): Promise<number | undefined> => num(await getSetting(SNOOZED_UNTIL, d));

export const snoozeNudge = (until: number, d: LiftDB = db): Promise<void> => setSetting(SNOOZED_UNTIL, String(until), d);

/**
 * When the oldest of this phone's data was made: its programs (one-off workouts included),
 * weigh-ins and timers. Undefined when there's none. Small tables only, so it's cheap to watch.
 */
export async function firstDataAt(d: LiftDB = db): Promise<number | undefined> {
  let first: number | undefined;
  for (const k of ['programs', 'bodyEntries', 'timers'] as const) {
    for (const r of await d.recordTable(k).toArray()) {
      if (r.deletedAt === undefined || r.deletedAt === null) first = Math.min(first ?? Infinity, r.createdAt);
    }
  }
  return first;
}

export const setLastExportAt = (at: number, d: LiftDB = db): Promise<void> => setSetting(LAST_EXPORT, String(at), d);


/**
 * This phone's copy of every record, by `kind:id`, for planning a restore (planRestore's `local`).
 * Not while the shown space is still loading: a plan against part of it would put back records
 * older than the ones still on their way.
 */
export async function localLookup(d: LiftDB = db, expected?: { id?: string; role?: string; personal?: boolean }) {
  const all = new Map<string, BaseRecord>();
  const { destination, goals } = await d.transaction('r', [...TABLES], async () => {
    if (await d.loadingNow()) throw new SpaceLoadingError("this space is still loading. restore once it's all here.");
    for (const k of ALL_KINDS) for (const r of await d.recordTable(k).toArray()) all.set(`${k}:${r.id}`, r);
    const identity = await spaceIdentity(d);
    if (expected && (expected.id !== identity.id || expected.role !== identity.role || expected.personal !== identity.personal)) throw new SpaceChanged();
    return { destination: identity.token, goals: !identity.id ? await savedGoals(d) : undefined };
  });
  return Object.assign((kind: Kind, id: ID) => all.get(`${kind}:${id}`), { destination, goals });
}

// The destination belongs only to the interactive preview. Keep the portable plan unchanged.
export function previewRestore(
  local: Awaited<ReturnType<typeof localLookup>>,
  section: Parameters<typeof planRestore>[1],
  account: Parameters<typeof planRestore>[2],
  opts?: Parameters<typeof planRestore>[3],
) {
  const trained = trainedWeeks(section?.records.setLogs ?? [], id => local('setLogs', id));
  const preferPlan = (here: BaseRecord, row: BaseRecord) =>
    preferRestoredGoal(here as SetPlan, row as SetPlan, local.goals?.get(row.id), trained);
  return { ...planRestore(local, section, account, { ...opts, preferPlan }), destination: local.destination };
}

/**
 * Writes a restore plan in one transaction. Plain puts, so each row is marked as changed here
 * and sync pushes it with its own updatedAt, like any edit (the server applies its own rules).
 * Then the goals of every program it touched are worked out again. Run it inside `undoable`.
 *
 * The plan was made against the records here then; each row is checked again against them now,
 * in the same transaction, and goes in only if it's still newer (a sync may have brought a
 * newer copy since). Returns how many went in.
 */
export async function applyRestore(plan: RestorePlan & { destination?: string }): Promise<number> {
  return tx(async () => {
    if (plan.destination !== undefined && (plan.destination !== (await spaceIdentity()).token || await db.loadingNow())) throw new SpaceChanged();
    const offline = !(await spaceIdentity()).id;
    // Decide against the pre-restore history, before the file adds its own logs.
    const choices = new Set<ID>();
    if (offline) {
      const goals = await savedGoals(db);
      const trained = await incomingWeeks(db, plan.put.filter(p => p.kind === 'setLogs').map(p => p.row));
      const changed: SetPlan[] = [];
      for (const { kind, row } of plan.put) {
        if (kind !== 'setPlans' || !goals.has(row.id)) continue;
        const here = await db.setPlans.get(row.id);
        if (here && preferRestoredGoal(here, row as SetPlan, goals.get(row.id), trained)) {
          choices.add(row.id);
          changed.push(here);
        }
      }
      await checkLocalTraining(db, changed);
    }
    let put = 0;
    const programs = new Set<ID>();
    for (const { kind, row } of plan.put) {
      const here = await db.recordTable(kind).get(row.id);
      if (here && here.updatedAt >= row.updatedAt && !(kind === 'setPlans' && choices.has(row.id))) continue;
      await db.recordTable(kind).put({ ...row });
      if (offline && kind === 'setPlans' && row.deletedAt == null) await db.settings.put(baseline(row as SetPlan));
      put++;
      const p = (RECORD_KINDS as readonly Kind[]).includes(kind) ? programOf(kind as RecordKind, row) : undefined;
      if (p && plan.programs.has(p)) programs.add(p);
    }
    for (const p of programs) await regenerate(p);
    return put;
  });
}
