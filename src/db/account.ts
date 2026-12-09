import { db, newId, now } from './db';
import type { AccountSettings, BodyEntry, SavedTimer, Unit } from '../domain/types';
import type { IntervalTimer } from '../domain/intervals';
import { DEFAULT_PLATES, type PlateSet } from '../domain/plates';

/*
 * The account's own records: settings and body weight. They sync with the account, not a space
 * (see sync/account.ts), so they're the same whichever space this phone shows.
 */

const SETTINGS_ID = 'settings';

export type Settings = Required<Pick<AccountSettings, 'unit' | 'mark' | 'workoutView' | 'theme' | 'countdown'>> &
  Pick<AccountSettings, 'customTheme'> & {
    /** Every unit filled in: a unit never set is the default. */
    plates: Record<Unit, PlateSet>;
  };

export const DEFAULT_SETTINGS: Settings = { unit: 'lb', mark: { kind: 'color', color: 'accent' }, workoutView: 'programs', theme: 'midnight', countdown: 5, plates: DEFAULT_PLATES };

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
    countdown: live?.countdown ?? DEFAULT_SETTINGS.countdown,
    plates: { lb: live?.plates?.lb ?? DEFAULT_PLATES.lb, kg: live?.plates?.kg ?? DEFAULT_PLATES.kg },
  };
}

/** Changes some settings, keeping the rest. `plates` changes only the units it has. */
export async function updateAccountSettings(patch: Partial<Omit<Settings, 'plates'>> & { plates?: Partial<Record<Unit, PlateSet>> }): Promise<void> {
  await db.transaction('rw', db.accountSettings, async () => {
    const t = now();
    const cur = await db.accountSettings.get(SETTINGS_ID);
    await db.accountSettings.put({
      ...(cur?.deletedAt === undefined ? cur : undefined),
      ...patch,
      ...(patch.plates && { plates: { ...(cur?.deletedAt === undefined ? cur?.plates : undefined), ...patch.plates } }),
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
/** A day's body entry has a fixed id, so there's one per day: logging the same day again replaces it. */
const bodyEntryId = (date: string) => `w-${date}`;

/** That day's body entry, or undefined when there's none or it was deleted. */
export async function bodyEntryOn(date: string): Promise<BodyEntry | undefined> {
  const e = await db.bodyEntries.get(bodyEntryId(date));
  return e && e.deletedAt === undefined ? e : undefined;
}

export async function logBody(input: { date: string; weight?: number; bodyFat?: number; unit: Unit }): Promise<void> {
  const id = bodyEntryId(input.date);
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

// ---------- saved timers ----------

/** Saved timers, newest change first. */
export async function listTimers(): Promise<SavedTimer[]> {
  return (await db.timers.orderBy('updatedAt').reverse().toArray()).filter((t) => t.deletedAt === undefined);
}

/** Saves a timer: a new one, or changes to `id`. Returns its id. */
export async function saveTimer(name: string, timer: IntervalTimer, id?: string): Promise<string> {
  const t = now();
  const key = id ?? newId();
  await db.transaction('rw', db.timers, async () => {
    const cur = await db.timers.get(key);
    await db.timers.put({ id: key, name: name.trim(), timer, createdAt: cur?.createdAt ?? t, updatedAt: t });
  });
  return key;
}

export async function deleteTimer(id: string): Promise<void> {
  const t = now();
  await db.timers.update(id, { deletedAt: t, updatedAt: t });
}
