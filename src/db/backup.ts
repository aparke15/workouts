import { db, getSetting, setSetting, type LiftDB } from './db';

/*
 * Backups on this phone (see docs/specs/phase-24-data-safety.md). The settings here are about
 * this phone's storage, so they're phone settings (spaceLifecycle.ts SETTINGS): never synced,
 * and kept through a sign-out. A backup made on another device doesn't protect this one.
 */

/** Every backup setting starts with this. */
export const BACKUP_PREFIX = 'backup.';
/** When this phone last saved a backup file (epoch ms). */
export const LAST_EXPORT = `${BACKUP_PREFIX}lastExportAt`;

const num = (v: string | undefined): number | undefined => {
  const n = Number(v);
  return v !== undefined && Number.isFinite(n) && n > 0 ? n : undefined;
};

export const lastExportAt = async (d: LiftDB = db): Promise<number | undefined> => num(await getSetting(LAST_EXPORT, d));

export const setLastExportAt = (at: number, d: LiftDB = db): Promise<void> => setSetting(LAST_EXPORT, String(at), d);

