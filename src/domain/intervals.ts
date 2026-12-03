/*
 * Interval timers: tabata, EMOM, AMRAP, plain work and rest intervals, and combinations of them
 * (a HIIT timer is a list of blocks, repeated). Pure: a timer becomes a timeline of phases, and
 * where a run stands is worked out from the seconds it has been running. The runner (ui) only
 * keeps time and makes noise.
 */

export type TimerBlock =
  /** `rounds` of work then rest. */
  | { kind: 'tabata'; work: number; rest: number; rounds: number; label?: string }
  /** A new round at the top of every `every` seconds, `rounds` times. */
  | { kind: 'emom'; every: number; rounds: number; label?: string }
  /** As many rounds as possible in `time`. */
  | { kind: 'amrap'; time: number; label?: string }
  | { kind: 'work'; time: number; label?: string }
  | { kind: 'rest'; time: number; label?: string };

export type BlockKind = TimerBlock['kind'];

export interface IntervalTimer {
  blocks: TimerBlock[];
  /** Times through all the blocks. */
  repeat: number;
  /** Rest between times through (seconds); none after the last. */
  restBetween: number;
}

export const TIMER_LIMITS = { blocks: 30, rounds: 100, repeat: 20, seconds: 3600, label: 60, total: 4 * 3600 } as const;

export const BLOCK_LABEL: Record<BlockKind, string> = { tabata: 'tabata', emom: 'EMOM', amrap: 'AMRAP', work: 'work', rest: 'rest' };

/** A block as it comes when added: the classic version of each. */
export function newBlock(kind: BlockKind): TimerBlock {
  switch (kind) {
    case 'tabata':
      return { kind, work: 20, rest: 10, rounds: 8 };
    case 'emom':
      return { kind, every: 60, rounds: 10 };
    case 'amrap':
      return { kind, time: 600 };
    case 'work':
      return { kind, time: 45 };
    case 'rest':
      return { kind, time: 15 };
  }
}

export const single = (block: TimerBlock): IntervalTimer => ({ blocks: [block], repeat: 1, restBetween: 0 });

// ---------- timeline ----------

export type PhaseKind = 'ready' | 'work' | 'rest' | 'emom' | 'amrap';

export interface Phase {
  kind: PhaseKind;
  seconds: number;
  /** What to do, e.g. "burpees". */
  label?: string;
  /** Which block (index), and for tabata and EMOM which round of how many. */
  block: number;
  round?: number;
  rounds?: number;
  /** Which time through the blocks, of how many. */
  repeat: number;
  repeats: number;
}

/**
 * Every phase of a run, in order. `countdown` seconds of "get ready" come first. A rest that
 * would be the very last phase is left off: when the work is done, the timer is done.
 */
export function timeline(t: IntervalTimer, countdown = 0): Phase[] {
  const out: Phase[] = [];
  if (countdown > 0) out.push({ kind: 'ready', seconds: countdown, block: -1, repeat: 1, repeats: t.repeat });
  for (let r = 1; r <= t.repeat; r++) {
    const at = { repeat: r, repeats: t.repeat };
    t.blocks.forEach((b, block) => {
      const label = b.label?.trim() || undefined;
      switch (b.kind) {
        case 'tabata':
          for (let i = 1; i <= b.rounds; i++) {
            out.push({ kind: 'work', seconds: b.work, label, block, round: i, rounds: b.rounds, ...at });
            if (b.rest > 0) out.push({ kind: 'rest', seconds: b.rest, label, block, round: i, rounds: b.rounds, ...at });
          }
          break;
        case 'emom':
          for (let i = 1; i <= b.rounds; i++) out.push({ kind: 'emom', seconds: b.every, label, block, round: i, rounds: b.rounds, ...at });
          break;
        case 'amrap':
          out.push({ kind: 'amrap', seconds: b.time, label, block, ...at });
          break;
        case 'work':
        case 'rest':
          out.push({ kind: b.kind, seconds: b.time, label, block, ...at });
          break;
      }
    });
    if (r < t.repeat && t.restBetween > 0) out.push({ kind: 'rest', seconds: t.restBetween, label: 'rest between rounds', block: -1, ...at });
  }
  while (out.length > 1 && out[out.length - 1]!.kind === 'rest') out.pop();
  return out.filter((p) => p.seconds > 0);
}

export const totalSeconds = (phases: Phase[]): number => phases.reduce((n, p) => n + p.seconds, 0);

/** How long a timer runs, without the countdown. */
export const timerSeconds = (t: IntervalTimer): number => totalSeconds(timeline(t));

export interface Position {
  /** The phase running now (the last one once it's over). */
  index: number;
  /** Seconds into it, and left of it. */
  into: number;
  left: number;
  /** Seconds left of the whole run. */
  remaining: number;
  done: boolean;
}

/** Where a run stands `elapsed` seconds after it started. */
export function positionAt(phases: Phase[], elapsed: number): Position {
  let start = 0;
  const total = totalSeconds(phases);
  for (let i = 0; i < phases.length; i++) {
    const end = start + phases[i]!.seconds;
    if (elapsed < end) return { index: i, into: elapsed - start, left: end - elapsed, remaining: total - elapsed, done: false };
    start = end;
  }
  return { index: Math.max(0, phases.length - 1), into: phases[phases.length - 1]?.seconds ?? 0, left: 0, remaining: 0, done: true };
}

/** Seconds from the start to the start of phase `index`. */
export const phaseStart = (phases: Phase[], index: number): number => totalSeconds(phases.slice(0, index));

// ---------- what a run is logged as ----------

/**
 * What a workout logs for a timer: AMRAP, rounds and extra reps; EMOM, rounds completed; tabata,
 * reps in the lowest round; anything else (several blocks), done and the time it took.
 */
export type ResultKind = 'amrap' | 'emom' | 'tabata' | 'time';

export function resultKind(t: IntervalTimer): ResultKind {
  const work = t.blocks.filter((b) => b.kind !== 'rest');
  if (work.length !== 1) return 'time';
  const k = work[0]!.kind;
  return k === 'amrap' || k === 'emom' || k === 'tabata' ? k : 'time';
}

/** EMOM rounds in the whole timer (every time through). */
export const emomRounds = (t: IntervalTimer): number => t.repeat * t.blocks.reduce((n, b) => n + (b.kind === 'emom' ? b.rounds : 0), 0);

// ---------- describing ----------

const secs = (s: number): string => {
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  const r = s % 60;
  return r ? `${m}:${String(r).padStart(2, '0')}` : `${m} min`;
};

/** "tabata 20/10 × 8", "EMOM 1 min × 10", "AMRAP 12 min", "work 45s". */
export function describeBlock(b: TimerBlock): string {
  const what = b.label?.trim() ? ` ${b.label.trim()}` : '';
  switch (b.kind) {
    case 'tabata':
      return `tabata${what} ${b.work}/${b.rest} × ${b.rounds}`;
    case 'emom':
      return `${b.every === 60 ? 'EMOM' : `every ${secs(b.every)}`}${what} × ${b.rounds}`;
    case 'amrap':
      return `AMRAP${what} ${secs(b.time)}`;
    case 'work':
    case 'rest':
      return `${b.label?.trim() || b.kind} ${secs(b.time)}`;
  }
}

/** One line for a whole timer: a single block, or "4 blocks × 3 · 18 min". */
export function describeTimer(t: IntervalTimer): string {
  const total = timerSeconds(t);
  const length = total >= 60 ? `${Math.round(total / 60)} min` : `${total}s`;
  if (t.blocks.length === 1 && t.repeat === 1) return describeBlock(t.blocks[0]!);
  const blocks = t.blocks.length === 1 ? describeBlock(t.blocks[0]!) : `${t.blocks.length} blocks`;
  return `${blocks}${t.repeat > 1 ? ` × ${t.repeat}` : ''} · ${length}`;
}

// ---------- checking ----------

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === 'object' && v !== null && !Array.isArray(v);
const int = (v: unknown, min: number, max: number) => typeof v === 'number' && Number.isInteger(v) && v >= min && v <= max;
const label = (v: unknown) => v === undefined || v === null || (typeof v === 'string' && v.length <= TIMER_LIMITS.label);
const time = (v: unknown, min = 1) => int(v, min, TIMER_LIMITS.seconds);

function isBlock(v: unknown): boolean {
  if (!isObj(v) || !label(v['label'])) return false;
  switch (v['kind']) {
    case 'tabata':
      return time(v['work']) && time(v['rest'], 0) && int(v['rounds'], 1, TIMER_LIMITS.rounds);
    case 'emom':
      return time(v['every']) && int(v['rounds'], 1, TIMER_LIMITS.rounds);
    case 'amrap':
    case 'work':
    case 'rest':
      return time(v['time']);
    default:
      return false;
  }
}

/** A sane timer: within the limits, and no longer than four hours in all. */
export function isValidTimer(v: unknown): v is IntervalTimer {
  if (!isObj(v) || !Array.isArray(v['blocks']) || v['blocks'].length < 1 || v['blocks'].length > TIMER_LIMITS.blocks) return false;
  if (!v['blocks'].every(isBlock) || !int(v['repeat'], 1, TIMER_LIMITS.repeat) || !time(v['restBetween'], 0)) return false;
  return timerSeconds(v as unknown as IntervalTimer) <= TIMER_LIMITS.total;
}

// ---------- durations as typed ----------

/** "90", "1:30", "90s", "10m", "10 min" → seconds; anything else → undefined. */
export function parseDuration(text: string): number | undefined {
  const s = text.trim().toLowerCase();
  let m = /^(\d{1,3}):([0-5]\d)$/.exec(s);
  if (m) return Number(m[1]) * 60 + Number(m[2]);
  m = /^(\d{1,4})\s*(s|sec|secs|seconds?)?$/.exec(s);
  if (m) return Number(m[1]);
  m = /^(\d{1,3}(?:\.\d+)?)\s*(m|min|mins|minutes?)$/.exec(s);
  if (m) return Math.round(Number(m[1]) * 60);
  return undefined;
}

/** Seconds as m:ss (or s for under a minute), for a duration field. */
export const fmtDuration = (s: number): string => (s < 60 ? `${s}` : `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`);
