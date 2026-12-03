import { db, now } from './db';
import type { AccountSettings, BodyEntry, Unit } from '../domain/types';

/*
 * The account's own records: settings and body weight. They sync with the account, not a space
 * (see sync/account.ts), so they're the same whichever space this phone shows.
 */

const SETTINGS_ID = 'settings';

export type Settings = Required<Pick<AccountSettings, 'unit' | 'mark' | 'workoutView' | 'theme'>> & Pick<AccountSettings, 'customTheme'>;

export const DEFAULT_SETTINGS: Settings = { unit: 'lb', mark: { kind: 'color', color: 'green' }, workoutView: 'programs', theme: 'midnight' };

/** This account's settings, with defaults for anything never set. */
export async function getAccountSettings(): Promise<Settings> {
  const s = await db.accountSettings.get(SETTINGS_ID);
  const live = s && s.deletedAt === undefined ? s : undefined;
  return {
    unit: live?.unit ?? DEFAULT_SETTINGS.unit,
    mark: live?.mark ?? DEFAULT_SETTINGS.mark,
    workoutView: live?.workoutView ?? DEFAULT_SETTINGS.workoutView,
    // A custom theme with no colors (never set up) falls back to the default.
    theme: live?.theme === 'custom' && !live.customTheme ? DEFAULT_SETTINGS.theme : (live?.theme ?? DEFAULT_SETTINGS.theme),
    customTheme: live?.customTheme,
  };
}

export async function updateAccountSettings(patch: Partial<Settings>): Promise<void> {
  await db.transaction('rw', db.accountSettings, async () => {
    const t = now();
    const cur = await db.accountSettings.get(SETTINGS_ID);
    await db.accountSettings.put({
      ...(cur?.deletedAt === undefined ? cur : undefined),
      ...patch,
      id: SETTINGS_ID,
      createdAt: cur?.createdAt ?? t,
      updatedAt: t,
      deletedAt: undefined,
    });
  });
}

/** A day as YYYY-MM-DD, local time. */
export const dateKey = (t: number | Date = Date.now()): string => {
  const d = new Date(t);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

/** Logs a day's weigh-in; a second one the same day replaces it. Nothing to log removes it. */
export async function logBody(input: { date: string; weight?: number; bodyFat?: number; unit: Unit }): Promise<void> {
  const id = `w-${input.date}`;
  await db.transaction('rw', db.bodyEntries, async () => {
    const t = now();
    const cur = await db.bodyEntries.get(id);
    if (input.weight === undefined && input.bodyFat === undefined) {
      if (cur && cur.deletedAt === undefined) await db.bodyEntries.update(id, { deletedAt: t, updatedAt: t });
      return;
    }
    await db.bodyEntries.put({ id, date: input.date, weight: input.weight, bodyFat: input.bodyFat, unit: input.unit, createdAt: cur?.createdAt ?? t, updatedAt: t });
  });
}

export async function deleteBodyEntry(id: string): Promise<void> {
  const t = now();
  await db.bodyEntries.update(id, { deletedAt: t, updatedAt: t });
}

/** Weigh-ins, oldest first. */
export async function listBodyEntries(): Promise<BodyEntry[]> {
  return (await db.bodyEntries.orderBy('date').toArray()).filter((e) => e.deletedAt === undefined);
}
