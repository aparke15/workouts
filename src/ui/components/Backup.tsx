import { GoalConflict, GoalsChanged, type GoalResolution } from '../../db/restoredGoals';
import { GoalReview } from './GoalReview';
import { useEffect, useRef, useState } from 'react';
import { acrossTabs } from '../../sync/acrossTabs';
import { RestorePreviewChanged, applyRestore, localLookup, previewRestore, setLastExportAt } from '../../db/backup';
import { shareOrDownload } from '../../db/io';
import {
  BackupError,
  MAX_FILE_BYTES,
  backupFileName,
  describeCounts,
  describeSkipped,
  notABackup,
  parseBackup,
  restoreTarget,
  sectionLabel,
  summarize,
  type Backup,
  type SkipCounts,
} from '../../domain/backup';
import { syncConfigured } from '../../sync/config';
import type { BackupProgress } from '../../sync/backup';
import { accountGuard, makeBackup } from '../../sync/runner';
import { useSyncStatus } from '../../sync/status';
import { go } from '../router';
import { showToast } from '../toast';
import { undoable } from '../../db/undo';
import { useLoading } from '../hooks';
import { BottomSheet, Button } from './ui';

/*
 * The account screen's backup section: back up and restore (docs/specs/phase-24-data-safety.md).
 * Backing up is two steps: the file is made (reading the server can take a while), then saved
 * with a fresh tap, since Safari's share sheet needs one.
 */

/** `openBackUp`: arrived from the backup nudge, so the back-up sheet opens at once. */
export function BackupSection({ openBackUp = false }: { openBackUp?: boolean }) {
  const s = useSyncStatus();
  const [backingUp, setBackingUp] = useState(openBackUp);
  useEffect(() => {
    if (!openBackUp) return;
    setBackingUp(true);
    // Back to the plain account route, so closing the sheet (or a reload) doesn't open it again.
    go({ name: 'account' }, true);
  }, [openBackUp]);
  const [restoring, setRestoring] = useState<Picked>();
  const fileRef = useRef<HTMLInputElement>(null);
  const trainer = s.spaces?.some((x) => x.role === 'trainer' && !x.personal);
  return (
    <section className="flex flex-col gap-2" aria-labelledby="backup-title">
      <div id="backup-title" className="text-sm font-semibold uppercase tracking-wide text-dim">
        backup
      </div>
      <div className="grid grid-cols-2 gap-2">
        <Button onClick={() => setBackingUp(true)}>back up</Button>
        <Button onClick={() => fileRef.current?.click()}>restore</Button>
      </div>
      <input
        ref={fileRef}
        type="file"
        accept="application/json,.json"
        className="hidden"
        aria-label="backup file"
        onChange={(e) => {
          const f = e.target.files?.[0];
          e.target.value = '';
          if (f) void readBackup(f).then(setRestoring);
        }}
      />
      <p className="text-sm text-dim">
        one file with your programs, every logged set, notes, body weight, timers and settings{trainer ? ", and your clients' spaces" : ''}. it isn't encrypted: keep it
        somewhere private.
      </p>
      {backingUp && <BackupSheet onClose={() => setBackingUp(false)} />}
      {restoring && <RestoreSheet picked={restoring} onClose={() => setRestoring(undefined)} />}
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

/** A picked backup file, read and checked, or why it can't be restored. */
type Picked = { backup: Backup; skipped: SkipCounts } | { error: string };

export async function readBackup(file: File): Promise<Picked> {
  // Checked before reading: a huge file would stall the phone.
  if (file.size > MAX_FILE_BYTES) return { error: 'the file is over 64 MB' };
  let raw: unknown;
  try {
    raw = JSON.parse(await file.text());
  } catch {
    return { error: notABackup(undefined) };
  }
  try {
    return parseBackup(raw, Date.now());
  } catch (e) {
    return { error: e instanceof BackupError ? e.message : String(e) };
  }
}

/** Picks a section of the file, shows what merging it would do, and merges it (with undo). */
function RestoreSheet({ picked, onClose }: { picked: Picked; onClose: () => void }) {
  const s = useSyncStatus();
  const syncOn = syncConfigured() && !!s.email;
  const ctx = { syncOn, shown: s.space && { id: s.space.id, name: s.space.name, role: s.space.role, personal: s.space.personal } };
  const backup = 'backup' in picked ? picked.backup : undefined;
  const targets = backup?.spaces.map((sec) => restoreTarget(sec, ctx)) ?? [];
  const [at, setAt] = useState(() => {
    const ok = (i: number) => targets[i]?.ok === true;
    const same = backup?.spaces.findIndex((sec, i) => ok(i) && sec.id !== null && sec.id === ctx.shown?.id) ?? -1;
    const personal = backup?.spaces.findIndex((sec, i) => ok(i) && sec.personal) ?? -1;
    const first = targets.findIndex((t) => t.ok);
    return same >= 0 ? same : personal >= 0 ? personal : first;
  });
  const [plan, setPlan] = useState<ReturnType<typeof previewRestore> & { checkAccount: () => void }>();
  const [review, setReview] = useState<GoalConflict>();
  const [previewVersion, setPreviewVersion] = useState(0);
  const [planError, setPlanError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const target = targets[at];
  // A plan is made against what's here: made again when that changes under it.
  const loading = useLoading() !== undefined;
  const shownId = s.space?.id;

  useEffect(() => {
    if (!backup) return;
    let live = true;
    setPlan(undefined);
    setReview(undefined);
    setPlanError(undefined);
    const checkAccount = accountGuard(s.accountId);
    localLookup(undefined, ctx.shown ?? {}).then(
      (local) => {
        // With no section it can restore here, the account's own records still can be.
        const sec = target?.ok ? backup.spaces[at] : undefined;
        if (live) setPlan({ ...previewRestore(local, sec, backup.account, { asClient: target?.ok === true && target.asClient }), checkAccount });
      },
      (e: unknown) => live && setPlanError(e instanceof Error ? e.message : String(e)),
    );
    return () => {
      live = false;
    };
  }, [backup, at, target?.ok, loading, shownId, previewVersion, s.accountId, s.space?.role, s.space?.personal]);

  const restore = async (p: NonNullable<typeof plan>, resolution?: GoalResolution) => {
    setBusy(true);
    try {
      const { value: n, undo } = await acrossTabs(() => undoable(() => applyRestore(p, resolution, p.checkAccount)));
      showToast(`restored ${n.toLocaleString('en-US')} record${n === 1 ? '' : 's'}`, undo);
      onClose();
    } catch (e) {
      if (e instanceof GoalConflict) {
        setReview(e);
        return;
      }
      if (e instanceof RestorePreviewChanged || e instanceof GoalsChanged) {
        setPlan(undefined);
        setPreviewVersion(version => version + 1);
      }
      showToast(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  if (!backup) {
    return (
      <BottomSheet open onClose={onClose} title="restore">
        <p className="text-bad" role="alert">
          {'error' in picked ? picked.error : ''}
        </p>
      </BottomSheet>
    );
  }
  if (review && plan) {
    return (
      <BottomSheet open onClose={() => !busy && onClose()} title="review goals">
        <GoalReview review={review} source="backup" busy={busy} onCancel={onClose}
          onConfirm={sides => void restore(plan, { review, sides })} />
      </BottomSheet>
    );
  }
  const skipped = 'skipped' in picked ? describeSkipped(picked.skipped) : undefined;
  return (
    <BottomSheet open onClose={() => !busy && onClose()} title="restore">
      <p className="text-sm text-dim">merges the file into what's here: whichever copy of a record is newer wins, and nothing here is deleted for being missing from it.</p>
      {backup.spaces.length > 1 && (
        <fieldset className="flex flex-col gap-2">
          <legend className="mb-1 text-sm font-semibold uppercase tracking-wide text-dim">which programs</legend>
          {backup.spaces.map((sec, i) => {
            const t = targets[i]!;
            return (
              <label key={`${sec.id}-${i}`} className={`flex items-start gap-3 rounded-xl border border-line p-3 ${t.ok ? '' : 'text-dim'}`}>
                <input type="radio" name="section" className="mt-1 h-5 w-5" checked={at === i} disabled={!t.ok} onChange={() => setAt(i)} />
                <span>
                  <span className="block font-semibold">{sectionLabel(sec)}</span>
                  {!t.ok && <span className="text-sm">{t.why}</span>}
                </span>
              </label>
            );
          })}
        </fieldset>
      )}
      {backup.spaces.length === 1 && target && !target.ok && <p className="text-dim">{sectionLabel(backup.spaces[0]!)}: {target.why}</p>}
      {plan ? (
        <ul className="flex flex-col gap-1" aria-label="what it changes">
          {target?.ok && (
            <li>
              {sectionLabel(backup.spaces[at]!)}: {describeCounts(plan.space)}
            </li>
          )}
          <li>your account: {describeCounts(plan.account)}</li>
          {skipped && <li className="text-dim">{skipped}</li>}
        </ul>
      ) : planError ? (
        <p className="text-bad" role="alert">
          {planError}
        </p>
      ) : (
        <p className="text-dim">reading…</p>
      )}
      <Button variant="primary" size="lg" disabled={busy || !plan || plan.put.length === 0} onClick={() => plan && void restore(plan)}>
        {plan && plan.put.length === 0 ? 'nothing to restore' : 'restore'}
      </Button>
    </BottomSheet>
  );
}
