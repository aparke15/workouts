import type { RestorePlan } from '../domain/backup';
import { ALL_KINDS, type Kind } from '../domain/kinds';
import type { BaseRecord, ID } from '../domain/types';
import { db, getSetting, setSetting, type LiftDB } from './db';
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


/** This phone's copy of every record, by `kind:id`, for planning a restore (planRestore's `local`). */
export async function localLookup(d: LiftDB = db): Promise<(kind: Kind, id: ID) => BaseRecord | undefined> {
  const all = new Map<string, BaseRecord>();
  await d.transaction('r', [...ALL_KINDS], async () => {
    for (const k of ALL_KINDS) for (const r of await d.recordTable(k).toArray()) all.set(`${k}:${r.id}`, r);
  });
  return (kind, id) => all.get(`${kind}:${id}`);
}

/**
 * Writes a restore plan in one transaction. Plain puts, so each row is marked as changed here
 * and sync pushes it with its own updatedAt, like any edit (the server applies its own rules).
 * Then the goals of every program it touched are worked out again. Run it inside `undoable`.
 */
export async function applyRestore(plan: RestorePlan): Promise<number> {
  await tx(async () => {
    for (const { kind, row } of plan.put) await db.recordTable(kind).put({ ...row });
    for (const p of plan.programs) await regenerate(p);
  });
  return plan.put.length;
}
