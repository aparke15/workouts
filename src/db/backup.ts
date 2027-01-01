import { planRestore, type RestorePlan } from '../domain/backup';
import { ALL_KINDS, RECORD_KINDS, programOf, type Kind, type RecordKind } from '../domain/kinds';
import { baseline, GoalsChanged, resolveTraining, verifyResolution, type GoalResolution, incomingWeeks, preferRestoredGoal, savedGoals, trainedWeeks } from './restoredGoals';
import type { BaseRecord, ID, SetPlan } from '../domain/types';
import { restoredGoalKey, SpaceChanged, spaceIdentity, SpaceLoadingError, TABLES, db, getSetting, setSetting, withoutSyncMark, type LiftDB } from './db';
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
    for (const k of ALL_KINDS) for (const r of await d.recordTable(k).toArray()) all.set(`${k}:${r.id}`, withoutSyncMark(r));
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
  opts?: { asClient?: boolean },
) {
  // Keep the complete parsed input, including rows omitted from the preview.
  // Capture only the data and role, so the original local database snapshot
  // need not stay alive while the sheet is open.
  const select = restoreSelector(section, account, opts?.asClient);
  return { ...select(local), destination: local.destination, select };
}

function restoreSelector(
  section: Parameters<typeof planRestore>[1],
  account: Parameters<typeof planRestore>[2],
  asClient?: boolean,
) {
  const select = (local: Awaited<ReturnType<typeof localLookup>>) => {
    const trained = trainedWeeks(section?.records.setLogs ?? [], id => local('setLogs', id));
    const preferPlan = (here: BaseRecord, row: BaseRecord) =>
      preferRestoredGoal(here as SetPlan, row as SetPlan, local.goals?.get(row.id), trained);
    return planRestore(local, section, account, { asClient, preferPlan });
  };
  return Object.assign(select, { section, account, asClient });
}

export class RestorePreviewChanged extends Error {
  constructor() {
    super('restore preview changed. review the updated counts and confirm again.');
  }
}

function sameSelection(a: RestorePlan, b: RestorePlan) {
  return JSON.stringify(a.space) === JSON.stringify(b.space) &&
    JSON.stringify(a.account) === JSON.stringify(b.account) &&
    a.put.length === b.put.length &&
    a.put.every(({ kind, row }, i) => kind === b.put[i]?.kind && row.id === b.put[i]?.row.id);
}

/**
 * Writes a restore plan in one transaction. Plain puts, so each row is marked as changed here
 * and sync pushes it with its own updatedAt, like any edit (the server applies its own rules).
 * Then the goals of every program it touched are worked out again. Run it inside `undoable`.
 *
 * Recompute interactive previews inside the writer before applying any rows.
 * A changed selection requires a fresh confirmation. Portable plans without
 * preview context still get per-row checks. Returns how many went in.
 */
export async function applyRestore(
  preview: RestorePlan & { destination?: string; select?: ReturnType<typeof restoreSelector> },
  resolution?: GoalResolution,
  checkAccount?: () => void,
): Promise<number> {
  return tx(async () => {
    checkAccount?.();
    const identity = await spaceIdentity();
    if (preview.destination !== undefined && (preview.destination !== identity.token || await db.loadingNow())) throw new SpaceChanged();
    const plan = preview.select ? preview.select(await localLookup(db)) : preview;
    if (preview.select && !sameSelection(preview, plan)) throw new RestorePreviewChanged();
    const offline = !identity.id;
    // Decide against the pre-restore history, before the file adds its own logs.
    const choices = new Set<ID>();
    if (resolution && (!offline || !preview.select)) throw new GoalsChanged();
    let keep = new Map<ID, SetPlan>();
    if (offline) {
      const goals = await savedGoals(db);
      const selectedLogs = plan.put.filter(p => p.kind === 'setLogs').map(p => p.row);
      const trained = await incomingWeeks(db, selectedLogs);
      const changed: SetPlan[] = [];
      for (const { kind, row } of plan.put) {
        if (kind !== 'setPlans' || !goals.has(row.id)) continue;
        const here = await db.setPlans.get(row.id);
        if (here && preferRestoredGoal(here, row as SetPlan, goals.get(row.id), trained)) {
          choices.add(row.id);
          changed.push(here);
        }
      }
      const records = preview.select?.section?.records;
      ({ keep } = await resolveTraining(db, changed, {
        // Compare full slot structure, but only logs that can enter this merge.
        // Undo may have tombstoned a log more recently than the file's copy.
        records: () => records ? { ...records, setLogs: selectedLogs }
          : { setPlans: plan.put.filter(p => p.kind === 'setPlans').map(p => p.row) },
        revision: [preview.select?.section, preview.select?.account, plan.put],
        writable: !!records && !preview.select?.asClient,
      }, resolution));
    }
    let put = 0;
    const programs = new Set<ID>();
    for (const { kind, row } of plan.put) {
      const here = await db.recordTable(kind).get(row.id);
      if (here && here.updatedAt >= row.updatedAt && !(kind === 'setPlans' && choices.has(row.id))) continue;
      const retained = kind === 'setPlans' && keep.get(row.id);
      if (retained) {
        await db.setPlans.put(retained);
        await db.settings.delete(restoredGoalKey(row.id));
        put++;
        programs.add(retained.programId);
        continue;
      }
      await db.recordTable(kind).put({ ...row });
      if (offline && kind === 'setPlans' && row.deletedAt == null) await db.settings.put(baseline(row as SetPlan));
      put++;
      const p = (RECORD_KINDS as readonly Kind[]).includes(kind) ? programOf(kind as RecordKind, row) : undefined;
      if (p && plan.programs.has(p)) programs.add(p);
    }
    for (const p of programs) await regenerate(p);
    await verifyResolution(db, resolution);
    checkAccount?.();
    return put;
  });
}
