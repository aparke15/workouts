import type { LiftDB } from './db';
import { ACTIVE_PROGRAM } from './db';

/*
 * Builds before accounts seeded every new device with a sample program (and its template).
 * Signing in uploads whatever is on the phone, so an untouched sample would show up as the
 * new account's program. It's dropped instead; anything with logged sets, or renamed, is kept.
 */

const SEEDED = 'seeded';
const SAMPLE_NAMES = new Set(['current program', 'current program (template)']);

/** Removes the untouched sample program from a device that was never synced. Returns how many programs went. */
export async function dropLegacySample(d: LiftDB): Promise<number> {
  if ((await d.settings.get(SEEDED)) === undefined) return 0;
  return d.transaction('rw', [d.programs, d.days, d.exercises, d.setPlans, d.setLogs, d.settings], async () => {
    let dropped = 0;
    for (const p of await d.programs.toArray()) {
      if (!SAMPLE_NAMES.has(p.name)) continue;
      const logged = await d.setLogs.where('programId').equals(p.id).filter((l) => l.deletedAt === undefined).count();
      if (logged > 0) continue;
      await d.setPlans.where('programId').equals(p.id).delete();
      await d.setLogs.where('programId').equals(p.id).delete();
      await d.exercises.where('programId').equals(p.id).delete();
      await d.days.where('programId').equals(p.id).delete();
      await d.programs.delete(p.id);
      if ((await d.settings.get(ACTIVE_PROGRAM))?.value === p.id) await d.settings.delete(ACTIVE_PROGRAM);
      dropped++;
    }
    await d.settings.delete(SEEDED);
    return dropped;
  });
}
