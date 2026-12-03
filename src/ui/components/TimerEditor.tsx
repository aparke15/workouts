import { useEffect, useState } from 'react';
import {
  BLOCK_LABEL,
  TIMER_LIMITS,
  fmtDuration,
  isValidTimer,
  newBlock,
  parseDuration,
  timerSeconds,
  type BlockKind,
  type IntervalTimer,
  type TimerBlock,
} from '../../domain/intervals';
import { cx } from '../format';
import { clock } from '../restTimer';
import { Button, NumberInput, inputCls } from './ui';

/*
 * Builds a timer: blocks in order (tabata, EMOM, AMRAP, work, rest), each with an optional name
 * for what to do, and how many times to go through them. Used for saved timers and for an
 * interval exercise in a program.
 */

const KINDS: BlockKind[] = ['tabata', 'emom', 'amrap', 'work', 'rest'];

/** Seconds, typed as 45, 1:30 or 10m. Shows m:ss once you leave it. */
export function DurationInput({ label, value, onChange, min = 1 }: { label: string; value: number; onChange: (s: number) => void; min?: number }) {
  const [text, setText] = useState(fmtDuration(value));
  useEffect(() => {
    setText((t) => (parseDuration(t) === value ? t : fmtDuration(value)));
  }, [value]);
  const parsed = parseDuration(text);
  const ok = parsed !== undefined && parsed >= min && parsed <= TIMER_LIMITS.seconds;
  return (
    <input
      aria-label={label}
      inputMode="numeric"
      value={text}
      onFocus={(e) => e.currentTarget.select()}
      onChange={(e) => {
        setText(e.target.value);
        const s = parseDuration(e.target.value);
        if (s !== undefined && s >= min && s <= TIMER_LIMITS.seconds) onChange(s);
      }}
      onBlur={() => setText(fmtDuration(value))}
      className={cx(inputCls, 'h-12 text-center text-lg font-bold tabular-nums', !ok && 'border-bad')}
    />
  );
}

function Labeled({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="flex min-w-0 flex-1 flex-col gap-1">
      <span className="text-xs font-semibold uppercase tracking-wide text-dim">{label}</span>
      {children}
    </div>
  );
}

const count = (n: number | undefined, max: number) => Math.min(max, Math.max(1, Math.round(n ?? 1)));

function BlockFields({ block, index, onChange }: { block: TimerBlock; index: number; onChange: (b: TimerBlock) => void }) {
  const name = `block ${index + 1}`;
  switch (block.kind) {
    case 'tabata':
      return (
        <div className="flex gap-2">
          <Labeled label="work">
            <DurationInput label={`${name} work`} value={block.work} onChange={(work) => onChange({ ...block, work })} />
          </Labeled>
          <Labeled label="rest">
            <DurationInput label={`${name} rest`} min={0} value={block.rest} onChange={(rest) => onChange({ ...block, rest })} />
          </Labeled>
          <Labeled label="rounds">
            <NumberInput label={`${name} rounds`} className="h-12 text-lg" value={block.rounds} onChange={(n) => onChange({ ...block, rounds: count(n, TIMER_LIMITS.rounds) })} />
          </Labeled>
        </div>
      );
    case 'emom':
      return (
        <div className="flex gap-2">
          <Labeled label="every">
            <DurationInput label={`${name} every`} value={block.every} onChange={(every) => onChange({ ...block, every })} />
          </Labeled>
          <Labeled label="rounds">
            <NumberInput label={`${name} rounds`} className="h-12 text-lg" value={block.rounds} onChange={(n) => onChange({ ...block, rounds: count(n, TIMER_LIMITS.rounds) })} />
          </Labeled>
        </div>
      );
    default:
      return (
        <Labeled label="time">
          <DurationInput label={`${name} time`} value={block.time} onChange={(time) => onChange({ ...block, time })} />
        </Labeled>
      );
  }
}

export function TimerEditor({ value, onChange }: { value: IntervalTimer; onChange: (t: IntervalTimer) => void }) {
  const set = (blocks: TimerBlock[]) => onChange({ ...value, blocks });
  const move = (i: number, by: number) => {
    const b = [...value.blocks];
    const [x] = b.splice(i, 1);
    b.splice(i + by, 0, x!);
    set(b);
  };
  const total = timerSeconds(value);
  const valid = isValidTimer(value);
  return (
    <div className="flex flex-col gap-3">
      <ol aria-label="blocks" className="flex flex-col gap-2">
        {value.blocks.map((b, i) => (
          <li key={i} aria-label={`block ${i + 1}: ${BLOCK_LABEL[b.kind]}`} className="flex flex-col gap-2 rounded-2xl border border-line bg-base p-3">
            <div className="flex items-center gap-1">
              <span className="flex-1 font-bold">{BLOCK_LABEL[b.kind]}</span>
              <Button size="sm" variant="ghost" label={`move block ${i + 1} up`} disabled={i === 0} onClick={() => move(i, -1)}>
                ↑
              </Button>
              <Button size="sm" variant="ghost" label={`move block ${i + 1} down`} disabled={i === value.blocks.length - 1} onClick={() => move(i, 1)}>
                ↓
              </Button>
              <Button size="sm" variant="ghost" label={`remove block ${i + 1}`} disabled={value.blocks.length === 1} onClick={() => set(value.blocks.filter((_, j) => j !== i))}>
                ✕
              </Button>
            </div>
            <input
              className={inputCls}
              aria-label={`block ${i + 1} name`}
              placeholder={b.kind === 'rest' ? 'rest' : 'what, e.g. burpees (optional)'}
              maxLength={TIMER_LIMITS.label}
              value={b.label ?? ''}
              onChange={(e) => set(value.blocks.map((x, j) => (j === i ? { ...x, label: e.target.value || undefined } : x)))}
            />
            <BlockFields block={b} index={i} onChange={(nb) => set(value.blocks.map((x, j) => (j === i ? nb : x)))} />
          </li>
        ))}
      </ol>
      <div className="flex flex-col gap-1.5">
        <span className="text-xs font-semibold uppercase tracking-wide text-dim">add a block</span>
        <div className="flex flex-wrap gap-1.5">
          {KINDS.map((k) => (
            <button
              key={k}
              type="button"
              disabled={value.blocks.length >= TIMER_LIMITS.blocks}
              onClick={() => set([...value.blocks, newBlock(k)])}
              className="rounded-full border border-line px-3 py-1.5 text-sm font-semibold active:bg-pressed disabled:opacity-30"
            >
              + {BLOCK_LABEL[k]}
            </button>
          ))}
        </div>
      </div>
      <div className="flex gap-2">
        <Labeled label="times through">
          <NumberInput label="times through" className="h-12 text-lg" value={value.repeat} onChange={(n) => onChange({ ...value, repeat: count(n, TIMER_LIMITS.repeat) })} />
        </Labeled>
        {value.repeat > 1 && (
          <Labeled label="rest between">
            <DurationInput label="rest between" min={0} value={value.restBetween} onChange={(restBetween) => onChange({ ...value, restBetween })} />
          </Labeled>
        )}
      </div>
      <p className={cx('text-sm', valid ? 'text-dim' : 'font-semibold text-bad')} aria-live="polite">
        {valid ? `${clock(total)} in all` : `too long: a timer can run up to ${TIMER_LIMITS.total / 3600} hours.`}
      </p>
    </div>
  );
}
