import type { RestorePlan } from '../domain/backup';
import { ALL_KINDS, RECORD_KINDS, programOf, type Kind, type RecordKind } from '../domain/kinds';
import type { BaseRecord, ID } from '../domain/types';
import { SpaceLoadingError, TABLES, db, getSetting, setSetting, type LiftDB } from './db';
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
export async function localLookup(d: LiftDB = db): Promise<(kind: Kind, id: ID) => BaseRecord | undefined> {
  const all = new Map<string, BaseRecord>();
  await d.transaction('r', [...TABLES], async () => {
    if (await d.loadingNow()) throw new SpaceLoadingError("this space is still loading. restore once it's all here.");
    for (const k of ALL_KINDS) for (const r of await d.recordTable(k).toArray()) all.set(`${k}:${r.id}`, r);
  });
  return (kind, id) => all.get(`${kind}:${id}`);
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
export async function applyRestore(plan: RestorePlan): Promise<number> {
  return tx(async () => {
    let put = 0;
    const programs = new Set<ID>();
    for (const { kind, row } of plan.put) {
      const here = await db.recordTable(kind).get(row.id);
      if (here && here.updatedAt >= row.updatedAt) continue;
      await db.recordTable(kind).put({ ...row });
      put++;
      const p = (RECORD_KINDS as readonly Kind[]).includes(kind) ? programOf(kind as RecordKind, row) : undefined;
      if (p && plan.programs.has(p)) programs.add(p);
    }
    for (const p of programs) await regenerate(p);
    return put;
  });
}
