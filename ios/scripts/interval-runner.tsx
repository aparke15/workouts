// Test-only entry bundled in memory for a blank offline Chromium page.
import { createRoot } from 'react-dom/client';
import { flushSync } from 'react-dom';
import { IntervalRunner, type RunResult } from '../../src/ui/components/IntervalRunner';
import type { IntervalTimer } from '../../src/domain/intervals';

export type Script = { at: number; action: string }[];

// Drive real button handlers and interval callbacks. Jumping straight to a
// tick models a suspended tab without invoking any intervening callbacks.
export function run(timer: IntervalTimer, steps: Script): RunResult {
  let now = 0;
  let tick: (() => void) | undefined;
  let result: RunResult | null = null;
  const root = createRoot(document.createElement('div'));
  const { setInterval, clearInterval } = window;
  const clock = Date.now;
  Date.now = () => now;
  window.setInterval = ((fn: () => void) => { tick = fn; return 1; }) as typeof window.setInterval;
  window.clearInterval = () => { tick = undefined; };
  try {
    flushSync(() => root.render(<IntervalRunner timer={timer} title="Synthetic" countdown={3}
      onClose={value => { result = value; }} />));
    const tap = (label: string) => {
      const button = Array.from(document.querySelectorAll('button')).find(b =>
        (b.getAttribute('aria-label') ?? b.textContent).includes(label));
      if (!button || button.disabled) throw new Error('Unavailable action ' + label + ' at ' + now);
      flushSync(() => button.click());
    };
    for (const step of steps) {
      now = step.at;
      switch (step.action) {
        case 'tick':
          if (!tick) throw new Error('Expected a running timer at ' + now);
          flushSync(tick);
          break;
        case 'end': tap('end'); tap('tap to end'); break;
        case 'accept':
          if (tick) throw new Error('Timer still running');
          tap('done');
          break;
        default: tap(step.action);
      }
    }
    if (!result) throw new Error('Missing web runner result');
    return result;
  } finally {
    root.unmount();
    Date.now = clock;
    window.setInterval = setInterval;
    window.clearInterval = clearInterval;
  }
}
