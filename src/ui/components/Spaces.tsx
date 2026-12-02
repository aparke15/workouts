import { useState } from 'react';
import { spaceLabel, useSyncStatus, type SpaceInfo } from '../../sync/status';
import { showToast } from '../toast';
import { go } from '../router';
import { BottomSheet, Button, Field, inputCls } from './ui';

// The sync runner (and Supabase) load on demand; these only exist in builds with sync.
const runner = () => import('../../sync/runner');

async function attempt(p: Promise<unknown>, ok?: string): Promise<boolean> {
  try {
    await p;
    if (ok) showToast(ok);
    return true;
  } catch (e) {
    showToast(e instanceof Error ? e.message : String(e));
    return false;
  }
}

type Mode = 'list' | 'join' | 'add';

/** Switch between your own programs, your clients and your trainer; add a client; join a trainer. */
export function SpacesSheet({ open, initial = 'list', onClose }: { open: boolean; initial?: Mode; onClose: () => void }) {
  const s = useSyncStatus();
  const [mode, setMode] = useState<Mode>(initial);
  const [code, setCode] = useState('');
  const [name, setName] = useState('');
  const [busy, setBusy] = useState(false);
  const close = () => {
    setMode(initial);
    setCode('');
    setName('');
    onClose();
  };
  const act = async (p: () => Promise<unknown>, ok: string) => {
    setBusy(true);
    const worked = await attempt(p(), ok);
    setBusy(false);
    if (worked) {
      close();
      go({ name: 'today' });
    }
  };
  const title = mode === 'join' ? 'join a trainer' : mode === 'add' ? 'add a client' : 'switch';
  return (
    <BottomSheet open={open} onClose={close} title={title}>
      {mode === 'list' && (
        <>
          {(s.spaces ?? []).map((sp: SpaceInfo) => (
            <Button
              key={sp.id}
              size="lg"
              variant={sp.id === s.space?.id ? 'primary' : 'secondary'}
              disabled={busy || sp.id === s.space?.id}
              onClick={() => void act(async () => (await runner()).switchSpace(sp), `switched to ${spaceLabel(sp)}`)}
            >
              {spaceLabel(sp)}
            </Button>
          ))}
          {s.spaces && !s.spaces.some((sp) => sp.personal) && (
            <Button size="lg" disabled={busy} onClick={() => void act(async () => (await runner()).openMyPrograms(), 'switched to my programs')}>
              my programs
            </Button>
          )}
          {!s.spaces && <p className="text-sm text-dim">go online to see your other spaces.</p>}
          {s.accountType === 'trainer' ? (
            <div className="grid grid-cols-2 gap-2">
              <Button onClick={() => setMode('add')}>+ add a client</Button>
              <Button onClick={() => setMode('join')}>join a trainer</Button>
            </div>
          ) : (
            <Button onClick={() => setMode('join')}>join a trainer</Button>
          )}
        </>
      )}
      {mode === 'join' && (
        <>
          <p className="text-sm text-dim">your trainer sends you a code. their programs for you show up here, and your logged sets go back to them.</p>
          <input
            className={`${inputCls} text-center text-lg tracking-wider`}
            aria-label="invite code"
            autoCapitalize="off"
            autoCorrect="off"
            autoFocus
            value={code}
            onChange={(e) => setCode(e.target.value.trim())}
            placeholder="a1b2-c3d4-e5f6-a7b8"
          />
          <Button variant="primary" size="lg" disabled={busy || code.replace(/[^0-9a-z]/gi, '').length !== 16} onClick={() => void act(async () => (await runner()).joinTrainer(code), 'joined your trainer')}>
            join
          </Button>
        </>
      )}
      {mode === 'add' && (
        <>
          <p className="text-sm text-dim">you build their programs in a space of their own and send them its invite code. they log; you see their sets.</p>
          <Field label="client's name">
            <input className={inputCls} autoFocus value={name} onChange={(e) => setName(e.target.value)} />
          </Field>
          <Button variant="primary" size="lg" disabled={busy || !name.trim()} onClick={() => void act(async () => (await runner()).addClient(name), `added ${name.trim()}`)}>
            add client
          </Button>
        </>
      )}
    </BottomSheet>
  );
}

/** Which space this phone is showing, with the invite code while a new client hasn't joined. */
export function SpaceCard() {
  const s = useSyncStatus();
  const [open, setOpen] = useState(false);
  if (!s.email) return null;
  const sp = s.space;
  const waiting = sp && sp.role === 'trainer' && !sp.personal && sp.members < 2 && sp.inviteCode;
  return (
    <section className="rounded-2xl border border-line bg-panel p-4">
      <div className="flex items-center gap-3">
        <div className="min-w-0 flex-1">
          <div className="truncate text-lg font-bold">{sp ? spaceLabel(sp) : 'my programs'}</div>
        </div>
        <Button size="sm" onClick={() => setOpen(true)}>
          switch
        </Button>
      </div>
      {waiting && <InviteCode name={sp.name} code={sp.inviteCode ?? ''} expiresAt={sp.inviteExpiresAt} />}
      <SpacesSheet open={open} onClose={() => setOpen(false)} />
    </section>
  );
}

/** Shown 4-4-4-4 so it's easy to read out; dashes are ignored when it's typed in. */
const grouped = (code: string) => code.replace(/(.{4})(?!$)/g, '$1-');

export function InviteCode({ name, code, expiresAt }: { name: string; code: string; expiresAt?: number }) {
  const [busy, setBusy] = useState(false);
  const days = expiresAt === undefined ? undefined : Math.ceil((expiresAt - Date.now()) / 86400_000);
  const expired = days !== undefined && days <= 0;
  const renew = async () => {
    setBusy(true);
    await attempt((await runner()).newInviteCode(), 'new code made. the old one no longer works.');
    setBusy(false);
  };
  return (
    <div className="mt-3 flex flex-col gap-2 border-t border-line pt-3">
      <div className="text-sm text-dim">
        send {name} this invite code. it works once{expired ? '' : days !== undefined ? ` and expires in ${days} day${days === 1 ? '' : 's'}` : ''}.
      </div>
      {expired && <div className="text-sm font-semibold text-miss">this code has expired. make a new one.</div>}
      <button
        type="button"
        className="text-left font-mono text-xl tracking-wider"
        aria-label={`invite code ${code}`}
        onClick={() =>
          void navigator.clipboard?.writeText(code).then(
            () => showToast('code copied'),
            () => undefined,
          )
        }
      >
        {grouped(code)}
      </button>
      <Button size="sm" variant="ghost" disabled={busy} onClick={() => void renew()}>
        make a new code
      </Button>
    </div>
  );
}
