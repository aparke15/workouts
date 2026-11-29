import { useSyncStatus, type SyncStatus } from '../../sync/status';
import { cx } from '../format';
import { go } from '../router';

export function syncTone(s: SyncStatus): 'ok' | 'busy' | 'bad' | 'off' {
  if (s.phase === 'error') return 'bad';
  if (s.phase === 'syncing' || s.phase === 'offline' || (s.phase === 'idle' && s.pending > 0)) return 'busy';
  if (s.phase === 'idle') return 'ok';
  return 'off';
}

const dot = { ok: 'bg-hit', busy: 'bg-miss', bad: 'bg-red-500', off: 'bg-neutral-600' };

export function SyncDot({ status, className }: { status: SyncStatus; className?: string }) {
  return <span aria-hidden className={cx('inline-block size-2.5 rounded-full', dot[syncTone(status)], className)} />;
}

/** Header button: sync state at a glance, opens the sync screen. */
export function SyncBadge() {
  const s = useSyncStatus();
  const label = s.phase === 'idle' ? (s.pending > 0 ? 'saving…' : 'synced') : s.phase === 'syncing' ? 'syncing' : s.phase === 'offline' ? 'offline' : s.phase === 'error' ? 'sync error' : 'sync';
  return (
    <button type="button" onClick={() => go({ name: 'account' })} className="flex h-10 items-center gap-2 rounded-xl px-3 text-sm font-semibold text-dim active:bg-raised" aria-label={`sync: ${label}`}>
      <SyncDot status={s} />
      {label}
    </button>
  );
}
