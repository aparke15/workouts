import { checkInIdFor } from '../domain/ids';
import { hasAnything, type CheckInValues } from '../domain/checkIns';
import { LIMITS } from '../domain/validate';
import type { CheckIn } from '../domain/types';
import { db, now } from './db';

/*
 * The account's weekly check-ins (an account record, synced with body weight and settings by
 * sync/account.ts). One per week; emptying it deletes it.
 */

/** The live check-in for the week starting `weekStart`, if there is one. */
export async function checkInFor(weekStart: string): Promise<CheckIn | undefined> {
  const c = await db.checkIns.get(checkInIdFor(weekStart));
  return c && c.deletedAt === undefined ? c : undefined;
}

/** Saves the week's check-in. Nothing in it (no rating, no text) deletes it. */
export async function setCheckIn(weekStart: string, values: CheckInValues): Promise<void> {
  const id = checkInIdFor(weekStart);
  const text = values.text?.trim().slice(0, LIMITS.checkIn) || undefined;
  await db.transaction('rw', db.checkIns, async () => {
    const t = now();
    const cur = await db.checkIns.get(id);
    if (!hasAnything({ ...values, text })) {
      if (cur && cur.deletedAt === undefined) await db.checkIns.update(id, { deletedAt: t, updatedAt: t });
      return;
    }
    await db.checkIns.put({ id, weekStart, sleep: values.sleep, soreness: values.soreness, energy: values.energy, text, createdAt: cur?.createdAt ?? t, updatedAt: t });
  });
}
