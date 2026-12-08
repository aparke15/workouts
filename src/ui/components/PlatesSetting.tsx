import { useState } from 'react';
import { updateAccountSettings } from '../../db/account';
import { BAR_WEIGHTS, COMMON_BARS, PLATE_CHOICES } from '../../domain/plates';
import type { Unit } from '../../domain/types';
import { cx } from '../format';
import { run, useAccountSettings } from '../hooks';
import { NumberInput, Segmented } from './ui';

/**
 * The gym's barbell and plates, per unit: what the logger's plate line loads with. Plates are
 * pairs, as many of each size as needed.
 */
export function PlatesSetting() {
  const s = useAccountSettings();
  const [unit, setUnit] = useState<Unit | undefined>();
  if (!s) return null;
  const u = unit ?? s.unit;
  const set = s.plates[u];
  const save = (patch: Partial<typeof set>) => run(updateAccountSettings({ plates: { [u]: { ...set, ...patch } } }));
  // The offered sizes, plus any saved that aren't among them (from another phone, say).
  const sizes = [...new Set([...PLATE_CHOICES[u], ...set.plates])].sort((a, b) => b - a);
  const toggle = (p: number) => {
    const on = set.plates.includes(p);
    if (on && set.plates.length === 1) return;
    save({ plates: on ? set.plates.filter((x) => x !== p) : [...set.plates, p].sort((a, b) => b - a) });
  };
  const chip = (pressed: boolean, label: string, onClick: () => void, aria?: string) => (
    <button
      key={label}
      type="button"
      aria-pressed={pressed}
      aria-label={aria}
      onClick={onClick}
      className={cx('h-11 min-w-11 rounded-xl border px-3 font-semibold tabular-nums', pressed ? 'border-ink bg-ink text-on-ink' : 'border-line text-dim')}
    >
      {label}
    </button>
  );
  return (
    <section aria-label="plates" className="flex flex-col gap-2">
      <span className="text-sm font-semibold">bar and plates</span>
      <Segmented<Unit>
        label="plates for"
        value={u}
        onChange={setUnit}
        options={[
          { value: 'lb', label: 'lb' },
          { value: 'kg', label: 'kg' },
        ]}
      />
      <div className="flex flex-col gap-1">
        <span className="text-xs font-semibold uppercase tracking-wide text-dim">barbell ({u})</span>
        <div role="group" aria-label="barbell weight" className="flex flex-wrap items-center gap-2">
          {COMMON_BARS[u].map((b) => chip(set.bar === b, String(b), () => save({ bar: b }), `${b} ${u} bar`))}
          <NumberInput
            key={u}
            label={`barbell weight (${u})`}
            value={set.bar}
            onChange={(bar) => bar !== undefined && bar >= 0 && bar <= 1000 && save({ bar })}
            className="h-11 w-20"
          />
        </div>
      </div>
      <div className="flex flex-col gap-1">
        <span className="text-xs font-semibold uppercase tracking-wide text-dim">plates you have ({u})</span>
        <div role="group" aria-label="plates you have" className="flex flex-wrap gap-2">
          {sizes.map((p) => chip(set.plates.includes(p), String(p), () => toggle(p), `${p} ${u} plates`))}
        </div>
      </div>
      <span className="text-xs text-dim">
        for the plates to load in a workout. EZ bar {BAR_WEIGHTS.ez[u]} {u}, trap bar {BAR_WEIGHTS.trap[u]} {u}.
      </span>
    </section>
  );
}
