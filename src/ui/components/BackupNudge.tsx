import { useLiveQuery } from 'dexie-react-hooks';
import { firstDataAt, lastExportAt, snoozeNudge, snoozedUntil } from '../../db/backup';
import { getSetting } from '../../db/db';
import { SNOOZE_MS, backupNudge } from '../../domain/backup';
import { syncConfigured } from '../../sync/config';
import { LAST_SYNCED } from '../../sync/status';
import { go } from '../router';
import { Button } from './ui';

/**
 * The workout tab's reminder to back up, when nothing has left this phone for 30 days
 * (domain/backup.ts backupNudge). "later" hides it for a week. Never during a workout.
 */
export function BackupNudge({ workoutInProgress }: { workoutInProgress: boolean }) {
  const facts = useLiveQuery(async () => {
    const synced = Number(await getSetting(LAST_SYNCED));
    return {
      lastExportAt: await lastExportAt(),
      snoozedUntil: await snoozedUntil(),
      firstDataAt: await firstDataAt(),
      lastSyncedAt: Number.isFinite(synced) && synced > 0 ? synced : undefined,
    };
  }, []);
  if (!facts || !backupNudge({ ...facts, syncOn: syncConfigured(), workoutInProgress, now: Date.now() })) return null;
  return (
    <section aria-label="back up" className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
      <p>
        <span className="font-semibold">back up your training</span>: nothing has left this phone for 30 days, and Safari can clear a home-screen app's storage.
      </p>
      <div className="grid grid-cols-2 gap-2">
        <Button variant="primary" onClick={() => go({ name: 'account', backup: true })}>
          back up now
        </Button>
        <Button onClick={() => void snoozeNudge(Date.now() + SNOOZE_MS)}>later</Button>
      </div>
    </section>
  );
}
