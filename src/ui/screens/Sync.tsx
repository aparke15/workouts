import { useEffect, useState } from 'react';
import * as sync from '../../sync/runner';
import { useSyncStatus, type SpaceInfo } from '../../sync/status';
import { Button, Field, Header, Segmented, inputCls } from '../components/ui';
import { SyncDot } from '../components/SyncBadge';
import { showToast } from '../toast';

/** Account, shared space and sync status. Loaded on demand along with the Supabase client. */
export default function SyncScreen() {
  const s = useSyncStatus();
  return (
    <>
      <Header title="sync" back={{ name: 'programs' }} />
      <main className="flex flex-col gap-5 p-4">
        <Status />
        {s.phase === 'unconfigured' && <Unconfigured />}
        {s.phase === 'signed-out' && <SignIn />}
        {s.phase === 'no-space' && <PickSpace />}
        {s.space && <Space space={s.space} />}
        {s.email && (
          <section className="flex flex-col gap-2">
            <div className="text-sm text-dim">signed in as {s.email}</div>
            <Button variant="ghost" onClick={() => void act(sync.signOut(), 'signed out. your programs stay on this phone.')}>
              sign out
            </Button>
          </section>
        )}
      </main>
    </>
  );
}

/** Runs an action, toasting the result or the error. Returns whether it worked. */
async function act(p: Promise<unknown>, ok?: string): Promise<boolean> {
  try {
    await p;
    if (ok) showToast(ok);
    return true;
  } catch (e) {
    showToast(e instanceof Error ? e.message : String(e));
    return false;
  }
}

function Status() {
  const s = useSyncStatus();
  const when = s.lastSyncedAt
    ? new Date(s.lastSyncedAt).toLocaleTimeString([], {
        hour: 'numeric',
        minute: '2-digit',
      })
    : undefined;
  return (
    <section className="flex items-start gap-3 rounded-2xl border border-line bg-panel p-4" aria-live="polite">
      <SyncDot status={s} className="mt-1.5" />
      <div className="min-w-0 flex-1">
        <div className="font-semibold">{s.message}</div>
        <div className="text-sm text-dim">
          {s.space && (s.pending > 0 ? `${s.pending} change${s.pending === 1 ? '' : 's'} waiting to sync` : 'nothing waiting')}
          {s.space && when && ` · last synced ${when}`}
          {!s.space && s.phase !== 'unconfigured' && 'everything is saved on this phone'}
        </div>
      </div>
      {s.space && (
        <Button size="sm" disabled={s.phase === 'syncing'} onClick={() => void sync.syncNow()}>
          sync now
        </Button>
      )}
    </section>
  );
}

function Unconfigured() {
  return (
    <p className="text-dim">
      this build has no Supabase project, so everything stays on this device. to turn sync on, set <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code> and
      rebuild (see the README).
    </p>
  );
}

function SignIn() {
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const [sent, setSent] = useState(false);
  const [busy, setBusy] = useState(false);
  const go = async (p: Promise<unknown>, ok?: string) => {
    setBusy(true);
    const worked = await act(p, ok);
    setBusy(false);
    return worked;
  };
  return (
    <section className="flex flex-col gap-3">
      <p className="text-dim">sign in to share programs and logs between phones. we email you a code; no password.</p>
      <Field label="email">
        <input className={inputCls} type="email" inputMode="email" autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} disabled={sent} />
      </Field>
      {!sent ? (
        <Button variant="primary" size="lg" disabled={busy || !/\S+@\S+\.\S+/.test(email)} onClick={() => void go(sync.sendCode(email)).then((ok) => setSent(ok))}>
          email me a code
        </Button>
      ) : (
        <>
          <Field label="code from the email">
            <input
              className={`${inputCls} text-center text-2xl tracking-[0.3em]`}
              inputMode="numeric"
              autoComplete="one-time-code"
              autoFocus
              value={code}
              onChange={(e) => setCode(e.target.value.replace(/\D/g, '').slice(0, 10))}
            />
          </Field>
          <Button variant="primary" size="lg" disabled={busy || code.length < 6} onClick={() => void go(sync.verifyCode(email, code))}>
            sign in
          </Button>
          <Button variant="ghost" onClick={() => (setSent(false), setCode(''))}>
            use a different email
          </Button>
        </>
      )}
    </section>
  );
}

function PickSpace() {
  const [mine, setMine] = useState<SpaceInfo[] | null>(null);
  const [hasLocal, setHasLocal] = useState(false);
  const [mode, setMode] = useState<sync.JoinMode>('share');
  const [code, setCode] = useState('');
  const [name, setName] = useState('our programs');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    void sync.mySpaces().then(setMine, () => setMine([]));
    void sync.hasLocalPrograms().then(setHasLocal);
  }, []);
  const run = async (p: () => Promise<void>) => {
    setBusy(true);
    await act(p());
    setBusy(false);
  };
  const choice = hasLocal && (
    <div className="flex flex-col gap-1">
      <span className="text-sm font-semibold uppercase tracking-wide text-dim">this phone's programs</span>
      <Segmented<sync.JoinMode>
        label="this phone's programs"
        value={mode}
        onChange={setMode}
        options={[
          { value: 'share', label: 'share them too' },
          { value: 'replace', label: 'replace with shared' },
        ]}
      />
    </div>
  );
  return (
    <>
      {mine && mine.length > 0 && (
        <section className="flex flex-col gap-3">
          <div className="text-sm font-semibold uppercase tracking-wide text-dim">your spaces</div>
          {choice}
          {mine.map((sp) => (
            <Button key={sp.id} variant="primary" size="lg" disabled={busy} onClick={() => void run(() => sync.connectSpace(sp, mode))}>
              use “{sp.name}”
            </Button>
          ))}
        </section>
      )}
      <section className="flex flex-col gap-3">
        <div className="text-sm font-semibold uppercase tracking-wide text-dim">join with a code</div>
        <p className="text-sm text-dim">the person who made the space can find its code on their sync screen.</p>
        <input
          className={`${inputCls} text-center text-xl tracking-widest`}
          aria-label="invite code"
          autoCapitalize="off"
          autoCorrect="off"
          value={code}
          onChange={(e) => setCode(e.target.value.trim())}
          placeholder="a1b2c3d4"
        />
        {(!mine || mine.length === 0) && choice}
        <Button variant={mine?.length ? 'secondary' : 'primary'} size="lg" disabled={busy || code.length < 6} onClick={() => void run(() => sync.joinSpace(code, mode))}>
          join
        </Button>
      </section>
      <section className="flex flex-col gap-3">
        <div className="text-sm font-semibold uppercase tracking-wide text-dim">or start a new space</div>
        <p className="text-sm text-dim">everything on this phone is shared into it. then give the other person its code.</p>
        <input className={inputCls} aria-label="space name" value={name} onChange={(e) => setName(e.target.value)} />
        <Button disabled={busy || !name.trim()} onClick={() => void run(() => sync.createSpace(name))}>
          create space
        </Button>
      </section>
    </>
  );
}

function Space({ space }: { space: SpaceInfo }) {
  return (
    <section className="flex flex-col gap-2">
      <div className="text-sm font-semibold uppercase tracking-wide text-dim">shared space</div>
      <div className="rounded-2xl border border-line bg-panel p-4">
        <div className="text-lg font-bold">{space.name}</div>
        <div className="mt-1 text-sm text-dim">invite code</div>
        <button
          type="button"
          className="font-mono text-2xl tracking-widest"
          onClick={() =>
            void navigator.clipboard?.writeText(space.inviteCode).then(
              () => showToast('code copied'),
              () => undefined,
            )
          }
        >
          {space.inviteCode}
        </button>
        <div className="mt-2 text-sm text-dim">programs, edits and logged sets sync between everyone in this space. the active program is picked per phone.</div>
      </div>
    </section>
  );
}
