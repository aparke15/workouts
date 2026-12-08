import { useEffect, useState } from 'react';
import { setLastExportAt } from '../../db/backup';
import { shareOrDownload } from '../../db/io';
import { backupFileName, sectionLabel, summarize, type Backup } from '../../domain/backup';
import { syncConfigured } from '../../sync/config';
import type { BackupProgress } from '../../sync/backup';
import { makeBackup } from '../../sync/runner';
import { useSyncStatus } from '../../sync/status';
import { showToast } from '../toast';
import { BottomSheet, Button } from './ui';

/*
 * The account screen's backup section: back up and restore (docs/specs/phase-24-data-safety.md).
 * Backing up is two steps: the file is made (reading the server can take a while), then saved
 * with a fresh tap, since Safari's share sheet needs one.
 */

export function BackupSection() {
  const s = useSyncStatus();
  const [backingUp, setBackingUp] = useState(false);
  const trainer = s.spaces?.some((x) => x.role === 'trainer' && !x.personal);
  return (
    <section className="flex flex-col gap-2" aria-labelledby="backup-title">
      <div id="backup-title" className="text-sm font-semibold uppercase tracking-wide text-dim">
        backup
      </div>
      <div className="grid grid-cols-2 gap-2">
        <Button onClick={() => setBackingUp(true)}>back up</Button>
      </div>
      <p className="text-sm text-dim">
        one file with your programs, every logged set, notes, body weight, timers and settings{trainer ? ", and your clients' spaces" : ''}. it isn't encrypted: keep it
        somewhere private.
      </p>
      {backingUp && <BackupSheet onClose={() => setBackingUp(false)} />}
    </section>
  );
}

function progressText(p: BackupProgress | undefined): string {
  if (!p) return 'making backup…';
  const records = `${p.records.toLocaleString('en-US')} records`;
  return p.space > p.spaces ? `your account · ${records}` : `space ${p.space} of ${p.spaces} · ${records}`;
}

export function BackupSheet({ onClose }: { onClose: () => void }) {
  const s = useSyncStatus();
  const [progress, setProgress] = useState<BackupProgress>();
  const [made, setMade] = useState<Backup>();
  const [error, setError] = useState<string>();
  const [abort] = useState(() => new AbortController());
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    makeBackup({ onProgress: setProgress, signal: abort.signal }).then(setMade, (e: unknown) => {
      if (!abort.signal.aborted) setError(e instanceof Error ? e.message : String(e));
    });
    return () => abort.abort();
  }, [abort]);

  const cancel = () => {
    abort.abort();
    onClose();
  };

  const save = async (b: Backup) => {
    setSaving(true);
    try {
      const at = Date.now();
      const how = await shareOrDownload(backupFileName(at), JSON.stringify(b));
      if (how === 'cancelled') return;
      await setLastExportAt(at);
      // With sync, the browser is asked to keep this site's storage once there's a backup to protect.
      if (syncConfigured()) void navigator.storage?.persist?.().catch(() => undefined);
      showToast(how === 'shared' ? 'backup saved' : 'backup downloaded');
      onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setSaving(false);
    }
  };

  return (
    <BottomSheet open onClose={cancel} title="back up">
      {error ? (
        <p className="text-bad">couldn't make the backup: {error}</p>
      ) : !made ? (
        <>
          <p role="status" className="text-dim">
            {progressText(progress)}
          </p>
          <Button variant="ghost" onClick={cancel}>
            cancel
          </Button>
        </>
      ) : (
        <>
          {made.source === 'phone' && s.email && (
            <p role="alert" className="rounded-xl border border-line bg-base p-3 text-sm">
              offline: this backup has only {sectionLabel(made.spaces[0]!)} and what's on this phone.
            </p>
          )}
          <ul className="flex flex-col gap-1" aria-label="what's in it">
            {summarize(made).map((line) => (
              <li key={line}>{line}</li>
            ))}
          </ul>
          <Button variant="primary" size="lg" disabled={saving} onClick={() => void save(made)}>
            save file
          </Button>
        </>
      )}
    </BottomSheet>
  );
}
