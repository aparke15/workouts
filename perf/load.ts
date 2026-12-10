/* How busy the rest of this machine is: a trial that shared the processor with other work is run again. */
import { readFileSync, readdirSync } from 'node:fs';

interface Snap {
  at: number;
  busy: number;
  ours: number;
}

function snap(): Snap {
  const cpu = readFileSync('/proc/stat', 'utf8').split('\n')[0]!.trim().split(/\s+/).slice(1).map(Number);
  const busy = cpu.reduce((a, b) => a + b, 0) - cpu[3]! - cpu[4]!;
  const procs = new Map<number, { parent: number; ticks: number }>();
  for (const d of readdirSync('/proc')) {
    if (!/^\d+$/.test(d)) continue;
    try {
      const s = readFileSync(`/proc/${d}/stat`, 'utf8');
      const f = s.slice(s.lastIndexOf(')') + 2).split(' ');
      procs.set(Number(d), { parent: Number(f[1]), ticks: Number(f[11]) + Number(f[12]) });
    } catch {
      // gone since
    }
  }
  const mine = (pid: number): boolean => pid === process.pid || (procs.has(pid) && procs.get(pid)!.parent > 1 && mine(procs.get(pid)!.parent));
  let ours = 0;
  for (const [pid, p] of procs) if (mine(pid)) ours += p.ticks;
  return { at: performance.now(), busy, ours };
}

/** Call now, and the result later: cores used by anything that isn't this measurement. */
export function watchOthers(): () => number {
  const a = snap();
  return () => {
    const b = snap();
    return Math.max(0, (b.busy - a.busy - (b.ours - a.ours)) / 100 / ((b.at - a.at) / 1000));
  };
}

export const BUSY = 1;

/** Waits (up to `max` ms) for a moment in which other work uses less than BUSY cores. */
export async function calm(max = 240_000): Promise<void> {
  const until = performance.now() + max;
  for (;;) {
    const others = watchOthers();
    await new Promise((r) => setTimeout(r, 700));
    if (others() < BUSY || performance.now() > until) return;
  }
}
