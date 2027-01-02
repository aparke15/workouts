import { trainerName } from '../domain/hiddenEmail';
import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { checkInFor, setCheckIn } from '../db/checkIns';
import { CHECK_IN_FIELDS, RATINGS, hasAnything, ratingsLine, weekStartKey, type CheckInValues } from '../domain/checkIns';
import { LIMITS } from '../domain/validate';
import type { CheckIn, Rating } from '../domain/types';
import { useSyncStatus } from '../sync/status';
import { BottomSheet, Button, inputCls } from './components/ui';
import { cx } from './format';
import { run } from './hooks';
import { showToast, withUndo } from './toast';

/*
 * A client's weekly check-in (domain/checkIns.ts): a card on the workout tab while they're in a
 * trainer's space, and a sheet to fill it in. It's the client's own record; the trainer sees it
 * only if the client ticks "share my check-ins" for them.
 */

const runner = () => import('../sync/runner');

/** The card: "how's this week?" until this week has a check-in, then one line to tap and edit. */
export function CheckInCard() {
  const s = useSyncStatus();
  const week = weekStartKey(Date.now());
  // [checkIn] so "loaded, none" isn't "loading".
  const loaded = useLiveQuery(async () => [await checkInFor(week)] as const, [week]);
  const [open, setOpen] = useState(false);
  if (s.space?.role !== 'client' || !loaded) return null;
  const [current] = loaded;
  return (
    <>
      {current ? (
        <button
          type="button"
          onClick={() => setOpen(true)}
          aria-label={`weekly check-in: ${summary(current)}. edit`}
          className="flex min-h-11 items-center gap-2 rounded-2xl border border-line bg-panel px-4 py-2 text-left text-sm"
        >
          <span className="font-semibold text-hit">✓</span>
          <span className="min-w-0 flex-1 truncate">checked in: {summary(current)}</span>
          <span className="text-dim">edit</span>
        </button>
      ) : (
        <section aria-label="weekly check-in" className="flex items-center gap-3 rounded-2xl border border-line bg-panel p-4">
          <span className="min-w-0 flex-1">
            <span className="block font-bold">weekly check-in</span>
            <span className="text-sm text-dim">sleep, soreness, energy: ten seconds.</span>
          </span>
          <Button size="sm" onClick={() => setOpen(true)}>
            how's this week?
          </Button>
        </section>
      )}
      {open && <CheckInSheet week={week} current={current} onClose={() => setOpen(false)} />}
    </>
  );
}

const summary = (c: CheckIn) => ratingsLine(c) || (c.text ?? '').trim();

function CheckInSheet({ week, current, onClose }: { week: string; current: CheckIn | undefined; onClose: () => void }) {
  const [v, setV] = useState<CheckInValues>({ sleep: current?.sleep, soreness: current?.soreness, energy: current?.energy, text: current?.text ?? '' });
  const save = async () => {
    if (hasAnything(v)) {
      await setCheckIn(week, v);
      showToast('checked in');
    } else if (current) {
      await withUndo('check-in deleted', () => setCheckIn(week, {}));
    }
    onClose();
  };
  return (
    <BottomSheet open onClose={onClose} title="weekly check-in">
      {CHECK_IN_FIELDS.map((f) => (
        <RatingRow key={f.key} label={f.key} low={f.low} high={f.high} value={v[f.key]} onChange={(r) => setV((x) => ({ ...x, [f.key]: r }))} />
      ))}
      <label className="flex flex-col gap-1">
        <span className="text-sm font-semibold uppercase tracking-wide text-dim">anything your trainer should know</span>
        <textarea rows={2} maxLength={LIMITS.checkIn} className={`${inputCls} h-auto py-2`} value={v.text ?? ''} onChange={(e) => setV((x) => ({ ...x, text: e.target.value }))} />
      </label>
      <CheckInShare />
      <Button variant="primary" size="lg" disabled={!hasAnything(v) && !current} onClick={() => run(save())}>
        {hasAnything(v) || !current ? 'save' : 'delete check-in'}
      </Button>
      <p className="text-center text-xs text-dim">any one answer is enough. you can change it until the week ends.</p>
    </BottomSheet>
  );
}

/** Five buttons, 1 to 5, the words for each end underneath. Tapping the chosen one clears it. */
function RatingRow({ label, low, high, value, onChange }: { label: string; low: string; high: string; value: Rating | undefined; onChange: (r: Rating | undefined) => void }) {
  return (
    <div className="flex flex-col gap-1">
      <span className="text-sm font-semibold uppercase tracking-wide text-dim">{label}</span>
      <div role="radiogroup" aria-label={label} className="flex rounded-xl border border-line bg-base p-1">
        {RATINGS.map((r) => (
          <button
            key={r}
            type="button"
            role="radio"
            aria-checked={value === r}
            aria-label={`${label} ${r}${r === 1 ? ` (${low})` : r === 5 ? ` (${high})` : ''}`}
            onClick={() => onChange(value === r ? undefined : r)}
            className={cx('h-11 flex-1 rounded-lg font-semibold tabular-nums', value === r ? 'bg-ink text-on-ink' : 'text-dim')}
          >
            {r}
          </button>
        ))}
      </div>
      <span className="flex justify-between text-xs text-dim" aria-hidden>
        <span>{low}</span>
        <span>{high}</span>
      </span>
    </div>
  );
}

/**
 * "share my check-ins with {trainer}": per trainer, off until ticked, saved at once (like sharing
 * body weight). Shown in a client's space; on the check-in sheet and in the account tab.
 */
export function CheckInShare() {
  const s = useSyncStatus();
  // The box moves as soon as it's tapped; the server's answer settles it.
  const [want, setWant] = useState<boolean | null>(null);
  const sp = s.space;
  if (sp?.role !== 'client') return null;
  const sharing = want ?? s.checkInShares?.includes(sp.id) ?? false;
  const who = trainerName(sp.trainerEmail);
  const toggle = (on: boolean) => {
    setWant(on);
    void runner()
      .then((r) => r.setCheckInShare(on))
      .then(
        () => showToast(on ? `sharing your check-ins with ${who}` : `stopped sharing your check-ins with ${who}`),
        (e: unknown) => showToast(e instanceof Error ? e.message : String(e)),
      )
      .finally(() => setWant(null));
  };
  return (
    <label className="flex items-center gap-3 rounded-xl border border-line p-3">
      <input type="checkbox" className="h-5 w-5" checked={sharing} disabled={s.checkInShares === undefined} onChange={(e) => toggle(e.target.checked)} />
      <span>
        <span className="block font-semibold">share my check-ins with {who}</span>
        <span className="text-sm text-dim">{sharing ? 'they see your ratings and note on their clients overview. ' : 'off: only you see your check-ins. '}they stay yours if you leave.</span>
      </span>
    </label>
  );
}
