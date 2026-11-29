import { useState } from 'react';
import { spaceLabel, useCanEdit, useSyncStatus, type SpaceInfo } from '../../sync/status';
import { syncConfigured } from '../../sync/config';
import { showToast } from '../toast';
import { go } from '../router';
import { BottomSheet, Button, Empty, Field, inputCls } from './ui';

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
      go({ name: 'programs' });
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
            className={`${inputCls} text-center text-xl tracking-widest`}
            aria-label="invite code"
            autoCapitalize="off"
            autoCorrect="off"
            autoFocus
            value={code}
            onChange={(e) => setCode(e.target.value.trim())}
            placeholder="a1b2c3d4"
          />
          <Button variant="primary" size="lg" disabled={busy || code.length < 6} onClick={() => void act(async () => (await runner()).joinTrainer(code), 'joined your trainer')}>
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
          <div className="text-sm text-dim">showing</div>
          <div className="truncate text-lg font-bold">{sp ? spaceLabel(sp) : 'my programs'}</div>
        </div>
        <Button size="sm" onClick={() => setOpen(true)}>
          switch
        </Button>
      </div>
      {waiting && <InviteCode name={sp.name} code={sp.inviteCode ?? ''} />}
      <SpacesSheet open={open} onClose={() => setOpen(false)} />
    </section>
  );
}

export function InviteCode({ name, code }: { name: string; code: string }) {
  return (
    <div className="mt-3 border-t border-line pt-3">
      <div className="text-sm text-dim">send {name} this invite code. it works once.</div>
      <button
        type="button"
        className="font-mono text-2xl tracking-widest"
        aria-label={`invite code ${code}`}
        onClick={() =>
          void navigator.clipboard?.writeText(code).then(
            () => showToast('code copied'),
            () => undefined,
          )
        }
      >
        {code}
      </button>
    </div>
  );
}

/** Nothing here yet: make a program, or (with sync) join a trainer. */
export function GetStarted() {
  const canEdit = useCanEdit();
  const [joining, setJoining] = useState(false);
  if (!canEdit) return <Empty>your trainer hasn't added a program yet. it shows up here when they do.</Empty>;
  return (
    <section className="flex flex-col gap-3 rounded-2xl border border-dashed border-line p-6 text-center">
      <div className="text-lg font-bold">no programs yet</div>
      <Button variant="primary" size="lg" onClick={() => go({ name: 'new' })}>
        create a program
      </Button>
      {syncConfigured() && (
        <>
          <Button size="lg" onClick={() => setJoining(true)}>
            join a trainer
          </Button>
          <SpacesSheet open={joining} initial="join" onClose={() => setJoining(false)} />
        </>
      )}
    </section>
  );
}
