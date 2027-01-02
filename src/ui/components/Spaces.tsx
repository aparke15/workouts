import { hiddenDetail, trainerName } from '../../domain/hiddenEmail';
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

/** Which space this is (yours, a client's, your trainer's), with a way to switch. */
export function SpaceChip() {
  const s = useSyncStatus();
  const [open, setOpen] = useState(false);
  if (!s.email || !s.space) return null;
  return (
    <>
      <button
        type="button"
        className="mt-1 inline-flex max-w-full items-center gap-1.5 rounded-full border border-line bg-panel py-1 pl-3 pr-2.5 text-sm font-semibold text-ink active:bg-pressed"
        aria-label={`showing ${spaceLabel(s.space)}. switch`}
        onClick={() => setOpen(true)}
      >
        <span className="truncate">{spaceLabel(s.space)}</span>
        <span aria-hidden className="text-xs text-dim">
          ▼
        </span>
      </button>
      <SpacesSheet open={open} onClose={() => setOpen(false)} />
    </>
  );
}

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
    // A switch can outlast this sheet (the screen under it changes with the space) and take a
    // while; if you've moved on by the time it's done, you stay where you are.
    const from = location.hash;
    setBusy(true);
    const worked = await attempt(p(), ok);
    setBusy(false);
    if (worked) {
      close();
      if (location.hash === from) go({ name: 'today' });
    }
  };
  const title = mode === 'join' ? 'join a trainer' : mode === 'add' ? 'add a client' : 'switch';
  const spaces = s.spaces ?? [];
  const mine = spaces.find((sp) => sp.personal);
  const clients = spaces.filter((sp) => sp.role === 'trainer' && !sp.personal).sort((a, b) => a.name.localeCompare(b.name));
  const trainers = spaces.filter((sp) => sp.role === 'client');
  const row = (sp: SpaceInfo, label: string, sub?: string) => (
    <SpaceRow
      key={sp.id}
      label={label}
      sub={sub}
      current={sp.id === s.space?.id}
      disabled={busy}
      onClick={() => void act(async () => (await runner()).switchSpace(sp), `switched to ${spaceLabel(sp)}`)}
    />
  );
  return (
    <BottomSheet open={open} onClose={close} title={title}>
      {mode === 'list' && (
        <>
          {!s.spaces && <p className="text-sm text-dim">go online to see your other spaces.</p>}
          {s.spaces && (
            <SpaceGroup title="yours">
              {mine ? (
                row(mine, 'my programs', 'programs you write for yourself or to assign')
              ) : (
                <SpaceRow label="my programs" sub="programs you write for yourself or to assign" disabled={busy} onClick={() => void act(async () => (await runner()).openMyPrograms(), 'switched to my programs')} />
              )}
            </SpaceGroup>
          )}
          {clients.length > 0 && (
            <SpaceGroup
              title="clients"
              action={
                <button
                  type="button"
                  className="text-sm font-semibold text-ink"
                  onClick={() => {
                    close();
                    go({ name: 'clients' });
                  }}
                >
                  all at a glance ›
                </button>
              }
            >
              {clients.map((sp) => row(sp, sp.name, sp.members < 2 ? "hasn't joined yet" : undefined))}
            </SpaceGroup>
          )}
          {trainers.length > 0 && <SpaceGroup title={trainers.length === 1 ? 'your trainer' : 'your trainers'}>{trainers.map((sp) => row(sp, trainerName(sp.trainerEmail), hiddenDetail(sp.trainerEmail)))}</SpaceGroup>}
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

function SpaceGroup({ title, action, children }: { title: string; action?: React.ReactNode; children: React.ReactNode }) {
  return (
    <section aria-label={title} className="flex flex-col gap-1.5">
      <div className="flex items-baseline gap-2 px-1">
        <h3 className="flex-1 text-xs font-semibold uppercase tracking-wide text-dim">{title}</h3>
        {action}
      </div>
      <div className="divide-y divide-line overflow-hidden rounded-2xl border border-line bg-base">{children}</div>
    </section>
  );
}

/** One space to switch to; the one showing is marked and can't be picked again. */
function SpaceRow({ label, sub, current, disabled, onClick }: { label: string; sub?: string; current?: boolean; disabled?: boolean; onClick: () => void }) {
  return (
    <button
      type="button"
      aria-current={current ? 'true' : undefined}
      disabled={disabled || current}
      onClick={onClick}
      className="flex min-h-14 w-full items-center gap-3 px-4 py-2 text-left active:bg-pressed disabled:active:bg-transparent"
    >
      <span className="min-w-0 flex-1">
        <span className="block truncate font-semibold">{label}</span>
        {sub && <span className="block truncate text-sm text-dim">{sub}</span>}
      </span>
      {current ? <span className="text-sm font-semibold text-hit">✓ showing</span> : <span className="text-xl text-dim">›</span>}
    </button>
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
      {waiting && <InviteCode spaceId={sp.id} name={sp.name} code={sp.inviteCode ?? ''} expiresAt={sp.inviteExpiresAt} />}
      <SpacesSheet open={open} onClose={() => setOpen(false)} />
    </section>
  );
}

/** Shown 4-4-4-4 so it's easy to read out; dashes are ignored when it's typed in. */
const grouped = (code: string) => code.replace(/(.{4})(?!$)/g, '$1-');

export function InviteCode({ spaceId, name, code, expiresAt }: { spaceId: string; name: string; code: string; expiresAt?: number }) {
  const [busy, setBusy] = useState(false);
  const days = expiresAt === undefined ? undefined : Math.ceil((expiresAt - Date.now()) / 86400_000);
  const expired = days !== undefined && days <= 0;
  const renew = async () => {
    setBusy(true);
    await attempt((await runner()).newInviteCode(spaceId), 'new code made. the old one no longer works.');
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
