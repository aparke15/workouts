import { useState } from 'react';
import { COMMON_BARS, barOf, loadFor, plateSetFor, platesText, warmupRamp, type Load, type PlateSet } from '../../domain/plates';
import type { Exercise, Unit } from '../../domain/types';
import { cx } from '../format';
import { useAccountSettings } from '../hooks';
import { go } from '../router';
import { BottomSheet, Button } from './ui';

/*
 * The plates to load for a weight on a bar: one line under the weight stepper (no taps to see it),
 * and a sheet with the detail when it's tapped.
 */

/** The exercise's bar and plates, as set in the account. Undefined while settings load. */
export function usePlateSet(ex: Exercise): PlateSet | undefined {
  const s = useAccountSettings();
  return s && plateSetFor(barOf(ex), ex.progression.unit, s.plates);
}

const fmt = (n: number) => String(Math.round(n * 100) / 100);

/** "bar + 45 · 25 / side", "just the bar", or the plates alone with no bar. */
export function loadText(perSide: number[], bar: number): string {
  if (perSide.length === 0) return bar > 0 ? 'just the bar' : 'nothing';
  return `${bar > 0 ? 'bar + ' : ''}${platesText(perSide)} / side`;
}

/** Under the weight: what to load. Tap it for the plates sheet. */
export function PlateLine({ ex, weight, onWeight }: { ex: Exercise; weight: number; onWeight: (w: number) => void }) {
  const set = usePlateSet(ex);
  const [open, setOpen] = useState(false);
  if (!set) return null;
  const r = loadFor(weight, set);
  if (r.kind === 'underBar') {
    return <div className="flex min-h-11 items-center text-sm text-dim">less than the bar ({fmt(r.bar)})</div>;
  }
  const text =
    r.kind === 'exact'
      ? loadText(r.perSide, set.bar)
      : `can't load ${fmt(weight)}${r.below || r.above ? ` · nearest ${[r.below, r.above].filter((l): l is Load => !!l).map((l) => fmt(l.total)).join(' or ')}` : ''}`;
  return (
    <>
      <button
        type="button"
        aria-label={`plates: ${text}. show plates`}
        onClick={() => setOpen(true)}
        className={cx('-mt-2 flex min-h-11 items-center gap-2 rounded-xl text-left text-base font-semibold active:bg-pressed', r.kind === 'exact' ? 'text-ink' : 'text-miss')}
      >
        <span className="flex-1">{text}</span>
        <span aria-hidden className="text-dim">
          ›
        </span>
      </button>
      <PlatesSheet open={open} onClose={() => setOpen(false)} weight={weight} unit={ex.progression.unit} set={set} onWeight={onWeight} />
    </>
  );
}

/**
 * The plates for a weight, heaviest first, drawn on a bar. The bar can be changed here for a
 * look (another bar at the gym); that isn't saved. An unloadable weight offers the nearest ones.
 */
function PlatesSheet({ open, onClose, weight, unit, set, onWeight }: { open: boolean; onClose: () => void; weight: number; unit: Unit; set: PlateSet; onWeight: (w: number) => void }) {
  const [bar, setBar] = useState<number | undefined>();
  const b = bar ?? set.bar;
  const r = loadFor(weight, { ...set, bar: b });
  const bars = [...new Set([set.bar, ...COMMON_BARS[unit], 0])];
  const close = () => {
    setBar(undefined);
    onClose();
  };
  return (
    <BottomSheet open={open} onClose={close} title={`${fmt(weight)} ${unit}`}>
      <div role="group" aria-label="bar" className="flex flex-wrap gap-2">
        {bars.map((x) => (
          <button
            key={x}
            type="button"
            aria-pressed={x === b}
            onClick={() => setBar(x)}
            className={cx('h-11 rounded-xl border px-3 text-sm font-semibold', x === b ? 'border-ink bg-ink text-on-ink' : 'border-line text-dim')}
          >
            {x === 0 ? 'no bar' : `${fmt(x)} ${unit} bar`}
          </button>
        ))}
      </div>
      {r.kind === 'exact' && (
        <section aria-label="plates per side" className="flex flex-col gap-3">
          <div className="text-sm font-semibold uppercase tracking-wide text-dim">{r.perSide.length ? 'each side' : ''}</div>
          <div className="text-4xl font-bold tabular-nums">{r.perSide.length ? platesText(r.perSide) : b > 0 ? 'just the bar' : 'nothing to load'}</div>
          <BarDrawing perSide={r.perSide} plates={set.plates} />
          <div className="text-dim">
            {b > 0 ? `${fmt(b)} bar` : 'no bar'}
            {r.perSide.length > 0 && ` + ${fmt(r.perSide.reduce((s, p) => s + p, 0) * 2)} in plates`} = <span className="font-bold text-ink">{fmt(weight)} {unit}</span>
          </div>
        </section>
      )}
      {r.kind === 'underBar' && <p className="text-miss">less than the bar ({fmt(r.bar)} {unit}).</p>}
      {r.kind === 'nearest' && (
        <section aria-label="nearest loads" className="flex flex-col gap-2">
          <p className="font-semibold text-miss">
            can't load {fmt(weight)} {unit} with these plates. the nearest:
          </p>
          {[r.below, r.above].map(
            (l) =>
              l && (
                <Button
                  key={l.total}
                  size="lg"
                  onClick={() => {
                    onWeight(l.total);
                    close();
                  }}
                >
                  {fmt(l.total)} {unit} · {loadText(l.perSide, b)}
                </Button>
              ),
          )}
        </section>
      )}
      <Button variant="ghost" size="sm" onClick={() => go({ name: 'account' })}>
        change plates in settings
      </Button>
    </BottomSheet>
  );
}

/** One side of the bar, from the collar out: a block per plate, taller for heavier, its weight in text. */
function BarDrawing({ perSide, plates }: { perSide: number[]; plates: number[] }) {
  if (perSide.length === 0) return null;
  const heaviest = Math.max(...plates, ...perSide);
  return (
    <div aria-hidden className="flex h-28 items-center">
      <div className="h-3 w-10 rounded-l bg-faint" />
      <div className="h-8 w-2 bg-dim" />
      {perSide.map((p, i) => (
        <div key={i} className="flex h-full flex-col items-center justify-center">
          <div className="mx-px flex w-7 items-center justify-center rounded-sm bg-ink text-[10px] font-bold text-on-ink" style={{ height: `${Math.max(28, (p / heaviest) * 100)}%` }}>
            <span className="-rotate-90 whitespace-nowrap">{fmt(p)}</span>
          </div>
        </div>
      ))}
      <div className="h-3 flex-1 rounded-r bg-faint" />
    </div>
  );
}

/** Ticks kept for this browser tab only: they're not training records. */
function useTicks(key: string): [Set<number>, (i: number) => void] {
  const read = (): Set<number> => {
    try {
      const v: unknown = JSON.parse(sessionStorage.getItem(key) ?? '[]');
      return new Set(Array.isArray(v) ? v.filter((x): x is number => typeof x === 'number') : []);
    } catch {
      return new Set();
    }
  };
  const [state, setState] = useState(() => ({ key, ticks: read() }));
  // A new key (another exercise, or the workout loaded): its own ticks.
  if (state.key !== key) setState({ key, ticks: read() });
  const ticks = state.ticks;
  const setTicks = (t: Set<number>) => setState({ key, ticks: t });
  const toggle = (i: number) => {
    const next = new Set(ticks);
    if (next.has(i)) next.delete(i);
    else next.add(i);
    setTicks(next);
    try {
      sessionStorage.setItem(key, JSON.stringify([...next]));
    } catch {
      // Storage full or off: the ticks just don't outlive this screen.
    }
  };
  return [ticks, toggle];
}

/**
 * Warm-up sets before the first work set: the bar, then 50%, 70% and 85% of the work weight,
 * rounded down to loads that can be made. Collapsed until opened; ticked off here, never logged.
 * `tickKey` scopes the ticks (exercise, week, workout), so going back and forth keeps them.
 */
export function WarmupRow({ ex, work, tickKey }: { ex: Exercise; work: number; tickKey: string }) {
  const set = usePlateSet(ex);
  const [open, setOpen] = useState(false);
  const [ticks, toggle] = useTicks(`warmup:${tickKey}`);
  if (!set) return null;
  const ramp = warmupRamp(work, set);
  if (ramp.length === 0) return null;
  const unit = ex.progression.unit;
  return (
    <section aria-label="warm-up" className="flex flex-col gap-2 rounded-2xl border border-dashed border-line p-2">
      <button type="button" aria-expanded={open} onClick={() => setOpen(!open)} className="flex min-h-11 items-center gap-2 rounded-xl px-2 text-left font-semibold active:bg-pressed">
        <span className="flex-1">
          warm-up · {ramp.length} {ramp.length === 1 ? 'set' : 'sets'}
          {ticks.size > 0 && <span className="text-dim"> · {Math.min(ticks.size, ramp.length)} done</span>}
        </span>
        <span aria-hidden className="text-dim">
          {open ? '⌃' : '›'}
        </span>
      </button>
      {open &&
        ramp.map((w, i) => (
          <button
            key={i}
            type="button"
            aria-pressed={ticks.has(i)}
            onClick={() => toggle(i)}
            className={cx('flex min-h-12 items-center gap-3 rounded-xl border px-3 text-left', ticks.has(i) ? 'border-hit bg-hit/10' : 'border-line bg-panel')}
          >
            <span aria-hidden className={cx('flex h-6 w-6 items-center justify-center rounded-md border text-sm font-bold', ticks.has(i) ? 'border-hit text-hit' : 'border-line')}>
              {ticks.has(i) ? '✓' : ''}
            </span>
            <span className="flex-1 text-lg font-bold tabular-nums">
              {w.perSide.length === 0 && i === 0 ? 'bar' : `${fmt(w.weight)}`} × {w.reps}
            </span>
            <span className="text-sm text-dim">{w.perSide.length ? `${platesText(w.perSide)} / side` : `${fmt(w.weight)} ${unit}`}</span>
          </button>
        ))}
    </section>
  );
}
