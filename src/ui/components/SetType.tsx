import { allowedTypes, SET_TYPE_BADGES } from '../../domain/setTypes';
import type { Metric, SetType } from '../../domain/types';
import { cx, SET_TYPE_NAMES } from '../format';
import { BottomSheet } from './ui';

/** A set's type as a small pill: W, D, F or +. Never color alone: the letter is always there. */
export function SetTypeBadge({ type, className }: { type?: SetType; className?: string }) {
  if (!type) return null;
  const b = SET_TYPE_BADGES[type];
  return (
    <span
      role="img"
      aria-label={b.label}
      className={cx('inline-flex h-6 min-w-6 items-center justify-center rounded-full border border-line px-1.5 text-xs font-bold text-dim', className)}
    >
      {b.letter}
    </span>
  );
}

const HINTS: Record<'normal' | SetType, string> = {
  normal: 'a work set, judged against its goal',
  warmup: 'not counted in PRs or volume',
  drop: 'lighter, right after a set',
  failure: 'went as far as possible',
  amrap: 'as many reps as possible',
};

/** "set 3 is a…": pick the set's type. Nothing is logged until the set is. */
export function SetTypeSheet({
  open,
  onClose,
  setNumber,
  metric,
  value,
  onPick,
}: {
  open: boolean;
  onClose: () => void;
  setNumber: number;
  metric: Metric;
  value?: SetType;
  onPick: (t: SetType | undefined) => void;
}) {
  const options: ('normal' | SetType)[] = ['normal', ...allowedTypes(metric)];
  return (
    <BottomSheet open={open} onClose={onClose} title={`set ${setNumber} is a…`}>
      <div className="flex flex-col gap-2 pb-4">
        {options.map((o) => {
          const t = o === 'normal' ? undefined : o;
          const on = t === value;
          return (
            <button
              key={o}
              type="button"
              aria-pressed={on}
              onClick={() => {
                onPick(t);
                onClose();
              }}
              className={cx('flex min-h-14 items-center gap-3 rounded-2xl border p-3 text-left', on ? 'border-ink bg-raised' : 'border-line bg-panel')}
            >
              <span className="w-8 text-center">{t ? <SetTypeBadge type={t} /> : null}</span>
              <span className="flex-1">
                <span className="block text-lg font-bold">{o === 'normal' ? 'normal' : SET_TYPE_NAMES[o]}</span>
                <span className="block text-sm text-dim">{HINTS[o]}</span>
              </span>
            </button>
          );
        })}
      </div>
    </BottomSheet>
  );
}
