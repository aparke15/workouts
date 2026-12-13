import { useState } from 'react';
import { historyFor, quickFills } from '../domain/history';
import { similarTo } from '../domain/library';
import { swapsOf } from '../domain/swap';
import type { Exercise } from '../domain/types';
import type { FullProgram } from '../db/repo';
import { quickSwap } from '../db/swap';
import { NameField, useLibrary } from './components/LibraryPicker';
import { BottomSheet, Button } from './components/ui';
import { HowToBody, howToEntry } from './howto';
import { useHistories } from './history';
import { run } from './hooks';
import { go } from './router';
import { showToast } from './toast';
import { undoable } from '../db/undo';

/*
 * Quick swap (see domain/swap.ts) on screen: the sheet that swaps today's open sets, and the lines
 * that say what stood in for what.
 */

/** The name of the exercise a replacement stands in for. */
export function plannedName(full: FullProgram, ex: Exercise): string | undefined {
  if (!ex.swapOf) return undefined;
  return (full.exercises.find((e) => e.id === ex.swapOf) ?? full.archived.find((e) => e.id === ex.swapOf))?.name;
}

/** "↔ instead of leg press", under a replacement's name. */
export function InsteadOf({ full, ex }: { full: FullProgram; ex: Exercise }) {
  const name = plannedName(full, ex);
  return name ? <div className="truncate text-sm text-dim">↔ instead of {name}</div> : null;
}

/** For the trainer: the weeks an exercise was swapped for another one, for that workout only. */
export function SwappedWeeks({ full, ex }: { full: FullProgram; ex: Exercise }) {
  const swaps = [...swapsOf(full.exercises, ex.id)].sort(([a], [b]) => a - b);
  if (swaps.length === 0) return null;
  return (
    <ul aria-label="swapped for a workout" className="flex flex-col text-sm text-dim">
      {swaps.map(([week, r]) => (
        <li key={week}>
          ↔ {full.program.weeks > 1 ? `week ${week}: ` : ''}swapped for {r.name}
        </li>
      ))}
    </ul>
  );
}

/**
 * "Swap for today": up to five similar exercises from the library as big buttons (one tap swaps),
 * each with what was last done on it, or any name. Logged as the new exercise; the planned one
 * stays in the program.
 */
export function SwapTodaySheet({ open, onClose, ex, week, plannedAs }: { open: boolean; onClose: () => void; ex: Exercise; week: number; plannedAs: string }) {
  const [name, setName] = useState('');
  const [viewing, setViewing] = useState<string | null>(null);
  const library = useLibrary();
  const past = useHistories();
  const unit = ex.progression.unit;
  const last = (n: string) => {
    const h = past && historyFor(past.histories, n, ex.metric);
    return h ? quickFills(h, unit)[0] : undefined;
  };
  const suggestions = similarTo(ex.name, library)
    .filter((e) => e.metric === ex.metric)
    .slice(0, 5);
  const close = () => {
    setName('');
    setViewing(null);
    onClose();
  };
  const swap = (to: string) => {
    const n = to.trim();
    if (!n) return;
    run(
      undoable(() => quickSwap(ex.id, week, n, last(n)?.weight)).then(({ value: nid, undo }) => {
        close();
        go({ name: 'log', exerciseId: nid, week }, true);
        // Undo goes back to the exercise as it was.
        showToast(`swapped to ${n} for today`, () => undo().then(() => go({ name: 'log', exerciseId: ex.id, week }, true)));
      }),
    );
  };
  return (
    <BottomSheet open={open} onClose={close} title={viewing ? `how to · ${viewing}` : 'swap for today'}>
      {viewing ? (
        <>
          <button type="button" onClick={() => setViewing(null)} className="flex min-h-11 items-center gap-1 self-start text-sm font-semibold text-dim">
            ‹ back
          </button>
          <HowToBody name={viewing} />
        </>
      ) : (
        <>
          <p className="text-sm text-dim">today only. logged as the new exercise; {plannedAs} stays in the program.</p>
          {suggestions.length > 0 && (
            <div role="group" aria-label="similar exercises" className="flex flex-col gap-2">
              {suggestions.map((e) => {
                const fill = last(e.name);
                const hasHowTo = howToEntry(e.name, library) !== undefined;
                if (!hasHowTo) {
                  return (
                    <Button key={e.name} size="lg" onClick={() => swap(e.name)}>
                      <span className="flex w-full items-baseline justify-between gap-2">
                        <span className="truncate">{e.name}</span>
                        {fill && <span className="shrink-0 text-sm font-normal text-dim">{fill.label}</span>}
                      </span>
                    </Button>
                  );
                }
                return (
                  <div key={e.name} className="flex items-stretch overflow-hidden rounded-xl border border-line bg-raised">
                    <button
                      type="button"
                      onClick={() => swap(e.name)}
                      className="flex min-h-16 min-w-0 flex-1 items-center justify-between gap-2 px-4 text-left text-xl font-semibold text-ink active:bg-pressed"
                    >
                      <span className="truncate">{e.name}</span>
                      {fill && <span className="shrink-0 text-sm font-normal text-dim">{fill.label}</span>}
                    </button>
                    <button
                      type="button"
                      aria-label={`how to: ${e.name}`}
                      onClick={() => setViewing(e.name)}
                      className="min-h-11 min-w-16 shrink-0 border-l border-line px-3 text-sm font-semibold text-dim active:bg-pressed"
                    >
                      how to
                    </button>
                  </div>
                );
              })}
            </div>
          )}
          <div className="flex flex-col gap-1">
            <span className="text-sm font-semibold uppercase tracking-wide text-dim">something else</span>
            <NameField label="swap to" value={name} onChange={setName} metric={ex.metric === 'interval' ? undefined : ex.metric} onHowTo={setViewing} />
          </div>
          <Button variant="primary" size="lg" disabled={!name.trim()} onClick={() => swap(name)}>
            swap
          </Button>
        </>
      )}
    </BottomSheet>
  );
}
