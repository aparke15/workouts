import { useEffect, useRef, useState } from 'react';
import { dayHasWork, isDayComplete } from '../../domain/progress';
import type { FullProgram } from '../../db/repo';
import { cx } from '../format';
import { go } from '../router';
import { BottomSheet } from './ui';

const isWeekDone = (full: FullProgram, w: number) => full.days.some((d) => dayHasWork(full, d.id, w)) && full.days.every((d) => isDayComplete(full, d.id, w));

const weekLabel = (full: FullProgram, w: number, done: boolean) => `week ${w}${w === full.currentWeek ? ' (this week)' : ''}${done ? ', done' : ''}`;

/**
 * Which week of a program the workout tab shows. One row however long the program is: step a week
 * either way, tap the week for a sheet with all of them, or go back to this week.
 */
export function WeekPicker({ full, week }: { full: FullProgram; week: number }) {
  const [open, setOpen] = useState(false);
  const trigger = useRef<HTMLButtonElement>(null);
  const { program, currentWeek } = full;
  const done = isWeekDone(full, week);
  const show = (w: number) => go(w === currentWeek ? { name: 'today' } : { name: 'today', programId: program.id, week: w }, true);
  // The sheet and "this week" go away when used: keyboard focus goes to the week.
  const close = () => {
    setOpen(false);
    trigger.current?.focus();
  };
  // At either end the arrow just used is disabled, which would drop focus.
  const stepTo = (w: number) => {
    show(w);
    if (w === 1 || w === program.weeks) trigger.current?.focus();
  };
  const step = 'w-11 shrink-0 text-2xl leading-none active:bg-raised disabled:opacity-30';
  return (
    <div role="group" aria-label={`weeks of ${program.name}`} className="relative flex h-12 items-stretch overflow-hidden rounded-xl border border-line bg-base/30">
      <button type="button" aria-label="earlier week" disabled={week <= 1} onClick={() => stepTo(week - 1)} className={step}>
        ‹
      </button>
      <button
        ref={trigger}
        type="button"
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={weekLabel(full, week, done)}
        onClick={() => setOpen(true)}
        className="flex min-w-0 flex-1 items-center justify-center gap-1.5 whitespace-nowrap active:bg-raised"
      >
        <span className="font-bold tabular-nums">week {week}</span>
        {week === currentWeek && <span className="text-sm text-dim">this week</span>}
        {done && <span className="font-semibold text-hit">✓</span>}
        <span className="-mt-1 text-dim max-[359px]:hidden">⌄</span>
      </button>
      {week !== currentWeek && (
        <button
          type="button"
          onClick={() => {
            show(currentWeek);
            trigger.current?.focus();
          }}
          className="shrink-0 px-2 text-sm font-semibold underline underline-offset-4 active:bg-raised"
        >
          this week
        </button>
      )}
      <button type="button" aria-label="later week" disabled={week >= program.weeks} onClick={() => stepTo(week + 1)} className={step}>
        ›
      </button>
      {/* The arrows keep their names, so a step is said here. */}
      <span className="sr-only" aria-live="polite">
        {weekLabel(full, week, done)}
      </span>
      <BottomSheet open={open} onClose={close} title={`weeks of ${program.name}`}>
        <AllWeeks
          full={full}
          week={week}
          onPick={(w) => {
            show(w);
            close();
          }}
        />
      </BottomSheet>
    </div>
  );
}

/** Every week of the program, opened at the one showing. */
function AllWeeks({ full, week, onPick }: { full: FullProgram; week: number; onPick: (w: number) => void }) {
  const selected = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    selected.current?.focus({ preventScroll: true });
    selected.current?.scrollIntoView({ block: 'center' });
  }, []);
  return (
    <div className="grid grid-cols-6 gap-1.5">
      {Array.from({ length: full.program.weeks }, (_, i) => i + 1).map((w) => {
        const done = isWeekDone(full, w);
        const current = w === full.currentWeek;
        return (
          <button
            key={w}
            ref={w === week ? selected : undefined}
            type="button"
            aria-pressed={w === week}
            aria-label={weekLabel(full, w, done)}
            onClick={() => onPick(w)}
            className={cx(
              'flex h-12 flex-col items-center justify-center rounded-xl border font-semibold tabular-nums leading-tight',
              w === week ? 'border-ink bg-ink text-on-ink' : current ? 'border-ink' : 'border-line active:bg-raised',
            )}
          >
            {w}
            {(current || done) && (
              <span className={cx('text-xs leading-none', done && w !== week && 'text-hit')}>
                {current && 'now'}
                {done && '✓'}
              </span>
            )}
          </button>
        );
      })}
    </div>
  );
}
