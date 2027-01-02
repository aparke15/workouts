import { GoalReview } from '../components/GoalReview';
import * as sync from '../../sync/runner';
import { useSyncStatus, type AccountType, type SyncReview } from '../../sync/status';
import { useEffect, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { lastExportAt } from '../../db/backup';
import { storageLine } from '../../domain/backup';
import { isHiddenEmail, trainerName } from '../../domain/hiddenEmail';
import { BottomSheet, Button, Field, Header, inputCls } from '../components/ui';
import { BackupSection } from '../components/Backup';
import { SpaceCard } from '../components/Spaces';
import { SyncDot } from '../components/SyncBadge';
import { describeRecord, refusedReason } from '../format';
import { showToast } from '../toast';
import { useRoute } from '../router';
import { useLoading } from '../hooks';
import { LibraryAdmin } from './LibraryReview';
import { AccountSettingsCard } from '../components/AccountSettingsCard';
import { CheckInShare } from '../checkIn';
import { ReportProblem } from '../Report';

/** The account tab: who's signed in, which space is showing, sync, sign out. Loaded on demand along with the Supabase client. */
export default function AccountScreen() {
  const s = useSyncStatus();
  const route = useRoute();
  return (
    <>
      <Header title="account" />
      <main className="flex flex-col gap-5 p-4">
        {s.email && <Profile email={s.email} type={s.accountType} />}
        {s.phase === 'unconfigured' && (
          <p className="text-dim">
            this build has no Supabase project, so everything stays on this device. to turn sync on, set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code> and
            rebuild (see the README).
          </p>
        )}
        {s.email && (
          <section className="flex flex-col gap-2">
            <div className="text-sm font-semibold uppercase tracking-wide text-dim">showing</div>
            <SpaceCard />
            <p className="text-sm text-dim">
              {!s.space || s.space.personal
                ? 'your own programs. only you can see them.'
                : s.space.role === 'trainer'
                  ? `you build ${s.space.name}'s programs; their logged sets come back here.`
                  : 'your trainer builds the program; you log your sets.'}
            </p>
            {s.space && !s.space.personal && <SpaceActions />}
          </section>
        )}
        <AccountSettingsCard />
        {s.email && <LibraryAdmin />}
        <section className="flex flex-col gap-2">
          <div className="text-sm font-semibold uppercase tracking-wide text-dim">sync</div>
          <Status />
          {s.goalReview && <SyncGoals review={s.goalReview} />}
        </section>
        <BackupSection openBackUp={route.name === 'account' && route.backup === true} />
        {s.email && (
          <section className="flex flex-col gap-2">
            <Button variant="danger" onClick={() => void signOut()}>
              sign out
            </Button>
            <DeleteAccount />
          </section>
        )}
        <p className="text-center text-sm text-dim">
          <a className="underline underline-offset-2" href="/privacy.html">
            privacy policy
          </a>
          {' · '}
          <a className="underline underline-offset-2" href="/support.html">
            support
          </a>
        </p>
        {/* RepDB's license asks for this link, in these words. */}
        <a className="text-center text-sm text-dim underline underline-offset-2" href="https://repdb.co" target="_blank" rel="noopener noreferrer">
          Exercise data by RepDB (repdb.co)
        </a>
      </main>
    </>
  );
}

async function attempt(p: () => Promise<unknown>, ok: string): Promise<void> {
  try {
    await p();
    showToast(ok);
  } catch (e) {
    showToast(e instanceof Error ? e.message : String(e));
  }
}

/** Leave your trainer; or, for a client's space, remove the client or delete the space. */
function SpaceActions() {
  const s = useSyncStatus();
  // The switch moves as soon as it's tapped; the server's answer settles it.
  const [want, setWant] = useState<boolean | null>(null);
  const sp = s.space;
  if (!sp) return null;
  if (sp.role === 'client') {
    const sharing = want ?? s.bodyShares?.includes(sp.id) ?? false;
    const who = trainerName(sp.trainerEmail);
    const toggle = (on: boolean) => {
      setWant(on);
      void attempt(() => sync.setBodyShare(on), on ? `sharing your body weight with ${who}` : `stopped sharing your body weight with ${who}`).finally(() => setWant(null));
    };
    return (
      <>
        <label className="flex items-center gap-3 rounded-xl border border-line p-3">
          <input
            type="checkbox"
            className="h-5 w-5"
            checked={sharing}
            disabled={s.bodyShares === undefined}
            onChange={(e) => toggle(e.target.checked)}
          />
          <span>
            <span className="block font-semibold">share my body weight with {who}</span>
            <span className="text-sm text-dim">your weigh-ins and body fat %, shown on your progress for them. off by default; turn it off any time.</span>
          </span>
        </label>
        <CheckInShare />
        <Button
          variant="ghost"
          onClick={() =>
            confirm(`leave ${who}? you'll stop seeing their program here. they keep the program and the sets you've logged.`) &&
            void attempt(() => sync.leaveTrainer(sp.id), 'you left your trainer')
          }
        >
          leave this trainer
        </Button>
        <ReportProblem />
      </>
    );
  }
  return (
    <>
      <div className="grid grid-cols-2 gap-2">
        <Button
          size="sm"
          disabled={sp.members < 2}
          onClick={() => confirm(`remove ${sp.name}? they lose access to this program. it stays here, with a new invite code.`) && void attempt(() => sync.removeClient(sp.id), `${sp.name} removed`)}
        >
          remove client
        </Button>
        <Button
          size="sm"
          variant="danger"
          onClick={() =>
            confirm(`delete ${sp.name}'s space? its programs and every logged set are deleted for both of you. this can't be undone.`) &&
            void attempt(() => sync.deleteClientSpace(sp.id), `${sp.name}'s space deleted`)
          }
        >
          delete space
        </Button>
      </div>
      <ReportProblem />
    </>
  );
}

/** Deletes the account and its data, after typing "delete". */
function DeleteAccount() {
  const s = useSyncStatus();
  const [open, setOpen] = useState(false);
  const [typed, setTyped] = useState('');
  const [busy, setBusy] = useState(false);
  const trainer = s.accountType === 'trainer';
  return (
    <>
      <Button variant="ghost" onClick={() => setOpen(true)}>
        delete account
      </Button>
      <BottomSheet open={open} onClose={() => (setOpen(false), setTyped(''))} title="delete your account?">
        <p className="text-dim">
          this deletes your login, your own programs and every set you've logged in them.
          {trainer ? " every client space you've made is deleted too, so your clients lose those programs." : ''} sets you logged for a trainer are erased from their copy.
          this can't be undone.
        </p>
        {s.apple && (
          <p className="text-sm text-dim">
            you've used Apple to sign in. Apple keeps workout guy on its list of apps until you remove it there:{' '}
            <a className="underline underline-offset-2" href="https://support.apple.com/102571" target="_blank" rel="noreferrer">
              how to stop using Sign in with Apple
            </a>
            .
          </p>
        )}
        <Field label='type "delete" to confirm'>
          <input className={inputCls} autoCapitalize="off" autoCorrect="off" value={typed} onChange={(e) => setTyped(e.target.value)} />
        </Field>
        <Button
          variant="danger"
          size="lg"
          disabled={busy || typed.trim().toLowerCase() !== 'delete'}
          onClick={() => {
            setBusy(true);
            void attempt(sync.deleteAccount, 'your account was deleted').finally(() => setBusy(false));
          }}
        >
          delete my account
        </Button>
      </BottomSheet>
    </>
  );
}

function initials(email: string): string {
  const parts = (email.split('@')[0] ?? '').split(/[._+-]+/).filter(Boolean);
  const letters = parts.length > 1 ? (parts[0]?.[0] ?? '') + (parts[1]?.[0] ?? '') : (parts[0] ?? '?').slice(0, 2);
  return letters.toUpperCase();
}

function Profile({ email, type }: { email: string; type: AccountType | null | undefined }) {
  const hidden = isHiddenEmail(email);
  return (
    <section className="flex items-center gap-4" aria-label="signed in as">
      <span aria-hidden className="flex h-16 w-16 shrink-0 items-center justify-center rounded-full bg-ink text-xl font-bold text-on-ink">
        {hidden ? <span className="text-2xl">✓</span> : initials(email)}
      </span>
      <span className="min-w-0">
        <span className="block truncate text-lg font-bold">{hidden ? 'signed in with Apple' : email}</span>
        {hidden && <span className="block text-sm text-dim [overflow-wrap:anywhere]">your email is hidden. Apple forwards mail from {email}</span>}
        <span className="text-dim">{type === 'trainer' ? 'trainer account' : type === 'individual' ? 'individual account' : 'signed in'}</span>
      </span>
    </section>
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

/** Whether the browser keeps this site's storage under pressure; undefined where it can't say. */
function usePersisted(): boolean | undefined {
  const [kept, setKept] = useState<boolean>();
  useEffect(() => {
    let live = true;
    void navigator.storage
      ?.persisted?.()
      .then((v) => live && setKept(v))
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, []);
  return kept;
}

/** Last sync, what's waiting or refused, and the last backup on this phone: `last synced today 2:14 pm · 3 waiting · backed up never`. */
function StorageLine() {
  const s = useSyncStatus();
  const lastExport = useLiveQuery(() => lastExportAt(), []);
  const kept = usePersisted();
  const loading = useLoading() !== undefined;
  const parts = storageLine({ syncOn: !!s.email, lastSyncedAt: s.lastSyncedAt, waiting: s.pending, loading, refused: s.refused.length, lastExportAt: lastExport, now: Date.now() });
  return (
    <div className="text-sm text-dim" aria-label="storage">
      <div>
        {parts.map((p, i) => (
          <span key={p.text}>
            {i > 0 && ' · '}
            {p.refused ? (
              <a className="text-bad underline underline-offset-2" href="#refused" onClick={(e) => (e.preventDefault(), document.getElementById('refused')?.scrollIntoView({ behavior: 'smooth' }))}>
                {p.text}
              </a>
            ) : (
              p.text
            )}
          </span>
        ))}
      </div>
      {kept !== undefined && <div>storage: {kept ? 'kept' : 'Safari may clear it if unused'}</div>}
    </div>
  );
}

function SyncGoals({ review }: { review: SyncReview }) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  useEffect(() => setOpen(false), [review]);
  return (
    <>
      <Button onClick={() => setOpen(true)}>review goals</Button>
      <BottomSheet open={open} onClose={() => !busy && setOpen(false)} title="review goals">
        <GoalReview review={review.conflict} source="server" busy={busy} onCancel={() => setOpen(false)}
          onConfirm={sides => {
            setBusy(true);
            void sync.confirmGoals(review, sides)
              .catch(e => showToast(e instanceof Error ? e.message : String(e)))
              .finally(() => { setBusy(false); setOpen(false); });
          }} />
      </BottomSheet>
    </>
  );
}

function Status() {
  const s = useSyncStatus();
  return (
    <section className="flex items-start gap-3 rounded-2xl border border-line bg-panel p-4" aria-live="polite">
      <SyncDot status={s} className="mt-1.5" />
      <div className="min-w-0 flex-1">
        <div className="font-semibold">{s.message}</div>
        <StorageLine />
        {s.email && s.refused.length > 0 && (
          <div id="refused" className="mt-2 scroll-mt-4 text-sm">
            <div className="font-semibold text-bad">
              {s.refused.length === 1 ? "1 change couldn't sync" : `${s.refused.length} changes couldn't sync`}
            </div>
            <ul className="mt-1 list-disc pl-5 text-dim">
              {s.refused.map((r) => (
                <li key={`${r.kind}/${r.id}`}>
                  {describeRecord(r.kind, r.data)}: {refusedReason(r.reason)}
                </li>
              ))}
            </ul>
            <div className="mt-1 text-dim">it's still on this phone. edit or delete it to try again; everything else syncs as usual.</div>
          </div>
        )}
      </div>
      {s.email && (
        <Button size="sm" disabled={s.phase === 'syncing'} onClick={() => void sync.syncNow()}>
          sync now
        </Button>
      )}
    </section>
  );
}
