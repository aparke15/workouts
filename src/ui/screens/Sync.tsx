import * as sync from '../../sync/runner';
import { spaceLabel, useSyncStatus } from '../../sync/status';
import { Button, Header } from '../components/ui';
import { InviteCode } from '../components/Spaces';
import { SyncDot } from '../components/SyncBadge';
import { showToast } from '../toast';

/** Sync status and the account. Loaded on demand along with the Supabase client. */
export default function SyncScreen() {
  const s = useSyncStatus();
  return (
    <>
      <Header title="sync" back={{ name: 'programs' }} />
      <main className="flex flex-col gap-5 p-4">
        <Status />
        {s.phase === 'unconfigured' && (
          <p className="text-dim">
            this build has no Supabase project, so everything stays on this device. to turn sync on, set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code> and
            rebuild (see the README).
          </p>
        )}
        {s.space && (
          <section className="rounded-2xl border border-line bg-panel p-4">
            <div className="text-sm text-dim">showing</div>
            <div className="text-lg font-bold">{spaceLabel(s.space)}</div>
            <div className="mt-1 text-sm text-dim">
              {s.space.personal
                ? 'your own programs. only you can see them.'
                : s.space.role === 'trainer'
                  ? `you build ${s.space.name}'s programs; their logged sets come back here.`
                  : 'your trainer builds the program; you log your sets.'}
            </div>
            {s.space.role === 'trainer' && !s.space.personal && s.space.members < 2 && s.space.inviteCode && <InviteCode name={s.space.name} code={s.space.inviteCode} />}
          </section>
        )}
        {s.email && (
          <section className="flex flex-col gap-2">
            <div className="text-sm text-dim">
              signed in as {s.email}
              {s.accountType && ` · ${s.accountType === 'trainer' ? 'trainer' : 'individual'} account`}
            </div>
            <Button variant="ghost" onClick={() => void signOut()}>
              sign out
            </Button>
          </section>
        )}
      </main>
    </>
  );
}

async function signOut() {
  const waiting = await sync.unsyncedCount();
  if (waiting > 0 && !confirm(`${waiting} change${waiting === 1 ? " hasn't" : "s haven't"} synced yet and will be lost. sign out anyway?`)) return;
  try {
    await sync.signOut();
  } catch (e) {
    showToast(e instanceof Error ? e.message : String(e));
  }
}

function Status() {
  const s = useSyncStatus();
  const when = s.lastSyncedAt ? new Date(s.lastSyncedAt).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) : undefined;
  return (
    <section className="flex items-start gap-3 rounded-2xl border border-line bg-panel p-4" aria-live="polite">
      <SyncDot status={s} className="mt-1.5" />
      <div className="min-w-0 flex-1">
        <div className="font-semibold">{s.message}</div>
        <div className="text-sm text-dim">
          {s.space && (s.pending > 0 ? `${s.pending} change${s.pending === 1 ? '' : 's'} waiting to sync` : 'nothing waiting')}
          {s.space && when && ` · last synced ${when}`}
        </div>
      </div>
      {s.email && (
        <Button size="sm" disabled={s.phase === 'syncing'} onClick={() => void sync.syncNow()}>
          sync now
        </Button>
      )}
    </section>
  );
}
