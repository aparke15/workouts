import { useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { BLOCK_LABEL, phaseStart, positionAt, timeline, type IntervalTimer, type Phase } from '../../domain/intervals';
import { cx } from '../format';
import { beep, clock, tone, unlockAudio } from '../restTimer';

/*
 * Runs an interval timer full screen: a "get ready" countdown, then each phase with its time
 * left, beeps at every change and over the last three seconds, and a round counter for AMRAP.
 * Time comes from the clock, not from counting ticks, so it stays right when the phone sleeps
 * the page; the screen is kept awake while it runs where the browser allows. Colors switch at
 * once between work (the accent) and rest (the page), so a glance says which it is.
 */

export interface RunResult {
  /** Ran to the end (not ended early). */
  completed: boolean;
  /** Seconds of the timer itself (no countdown, no pauses). */
  seconds: number;
  /** Rounds counted with "+1 round" (AMRAP). */
  rounds: number;
  /** EMOM rounds that were finished. */
  emomRounds: number;
}

const phaseName = (p: Phase): string => {
  switch (p.kind) {
    case 'ready':
      return 'get ready';
    case 'work':
      return 'work';
    case 'rest':
      return 'rest';
    case 'emom':
      return `round ${p.round} of ${p.rounds}`;
    case 'amrap':
      return 'AMRAP';
  }
};

const nextLine = (p: Phase | undefined): string => {
  if (!p) return '';
  const what = p.kind === 'emom' ? BLOCK_LABEL.emom : p.kind === 'amrap' ? BLOCK_LABEL.amrap : p.kind;
  return `next: ${p.label ? `${p.label} · ` : ''}${what} ${clock(p.seconds)}`;
};

/** Keeps the screen on while `on` (and the page is showing). */
function useWakeLock(on: boolean) {
  useEffect(() => {
    if (!on || !('wakeLock' in navigator)) return;
    let lock: WakeLockSentinel | undefined;
    let live = true;
    const take = () => {
      if (document.visibilityState !== 'visible') return;
      navigator.wakeLock.request('screen').then(
        (l) => (live ? (lock = l) : void l.release()),
        () => undefined,
      );
    };
    take();
    document.addEventListener('visibilitychange', take);
    return () => {
      live = false;
      document.removeEventListener('visibilitychange', take);
      void lock?.release().catch(() => undefined);
    };
  }, [on]);
}

export function IntervalRunner({
  timer,
  title,
  countdown,
  onClose,
  doneLabel = 'done',
}: {
  timer: IntervalTimer;
  title: string;
  countdown: number;
  /** With how it went (also when ended early). */
  onClose: (result: RunResult | null) => void;
  doneLabel?: string;
}) {
  const phases = useMemo(() => timeline(timer, countdown), [timer, countdown]);
  const lead = countdown > 0 && phases[0]?.kind === 'ready' ? phases[0].seconds : 0;
  // Running time: wall clock minus pauses. `shift` moves it forward when a phase is skipped.
  const [startedAt] = useState(() => Date.now());
  const [pausedAt, setPausedAt] = useState<number>();
  const [pausedMs, setPausedMs] = useState(0);
  const [shift, setShift] = useState(0);
  const [now, setNow] = useState(() => Date.now());
  const [rounds, setRounds] = useState(0);
  const [endedAt, setEndedAt] = useState<number>();
  const [confirmEnd, setConfirmEnd] = useState(false);

  const elapsed = Math.max(0, ((pausedAt ?? endedAt ?? now) - startedAt - pausedMs) / 1000 + shift);
  const pos = positionAt(phases, elapsed);
  const finished = pos.done || endedAt !== undefined;
  const phase = phases[pos.index]!;
  const leftWhole = Math.ceil(pos.left - 1e-9);

  useWakeLock(!finished && pausedAt === undefined);

  useEffect(() => {
    if (finished || pausedAt !== undefined) return;
    const id = setInterval(() => setNow(Date.now()), 100);
    return () => clearInterval(id);
  }, [finished, pausedAt]);

  // Sounds: a long beep when a phase starts (high for work, low for rest), short ones over the
  // last three seconds of each phase, and the end-of-timer alarm.
  const heard = useRef({ index: -1, second: -1, done: false });
  useEffect(() => {
    const h = heard.current;
    if (pos.done && !h.done) {
      h.done = true;
      beep(3);
      return;
    }
    if (finished || pausedAt !== undefined) return;
    if (pos.index !== h.index) {
      h.index = pos.index;
      h.second = -1;
      if (phase.kind !== 'ready') tone(phase.kind === 'rest' ? 440 : 880, 450);
      navigator.vibrate?.(phase.kind === 'rest' ? 150 : 300);
    }
    if (leftWhole <= 3 && leftWhole >= 1 && leftWhole !== h.second) {
      h.second = leftWhole;
      tone(660, 120);
    }
  }, [pos.index, pos.done, leftWhole, phase.kind, finished, pausedAt]);

  const result = (): RunResult => {
    const ran = Math.max(0, Math.round(elapsed - lead));
    const emomDone = phases.filter((p, i) => p.kind === 'emom' && (i < pos.index || pos.done)).length;
    return { completed: pos.done, seconds: ran, rounds, emomRounds: emomDone };
  };

  const pause = () => setPausedAt(Date.now());
  const resume = () => {
    unlockAudio();
    if (pausedAt !== undefined) setPausedMs((ms) => ms + Date.now() - pausedAt);
    setPausedAt(undefined);
    setNow(Date.now());
  };
  const skip = () => {
    if (pos.index + 1 >= phases.length) setEndedAt(Date.now());
    else setShift((s) => s + (phaseStart(phases, pos.index + 1) - elapsed));
  };
  const end = () => {
    if (!confirmEnd) {
      setConfirmEnd(true);
      setTimeout(() => setConfirmEnd(false), 3000);
      return;
    }
    if (pausedAt !== undefined) {
      setPausedMs((ms) => ms + Date.now() - pausedAt);
      setPausedAt(undefined);
    }
    setEndedAt(Date.now());
  };

  const working = phase.kind === 'work' || phase.kind === 'emom' || phase.kind === 'amrap';
  const amrap = phases.some((p) => p.kind === 'amrap');
  const r = finished ? result() : undefined;
  const sub = [
    phase.kind !== 'emom' && phase.round !== undefined ? `round ${phase.round} of ${phase.rounds}` : undefined,
    phase.repeats > 1 && phase.kind !== 'ready' ? `set ${phase.repeat} of ${phase.repeats}` : undefined,
  ]
    .filter(Boolean)
    .join(' · ');

  return createPortal(
    <div
      role="dialog"
      aria-modal="true"
      aria-label={`${title} timer`}
      className={cx(
        'pt-safe pb-safe fixed inset-0 z-[60] flex flex-col px-4',
        finished ? 'bg-base text-ink' : working ? 'bg-hit text-on-hit' : phase.kind === 'ready' ? 'bg-raised text-ink' : 'bg-base text-ink',
      )}
    >
      <div className="flex min-h-12 items-center gap-2">
        <div className="min-w-0 flex-1 truncate text-lg font-bold">{title}</div>
        {!finished && (
          <div className="text-sm font-semibold tabular-nums opacity-75" aria-label="time left in all">
            {clock(Math.ceil(pos.remaining))} left
          </div>
        )}
      </div>
      <div className="h-1.5 overflow-hidden rounded-full bg-current/15">
        <div
          className="h-full bg-current"
          style={{
            width: `${Math.min(
              100,
              (elapsed /
                Math.max(
                  1,
                  phases.reduce((n, p) => n + p.seconds, 0),
                )) *
                100,
            )}%`,
          }}
        />
      </div>

      {finished && r ? (
        <div className="flex flex-1 flex-col items-center justify-center gap-3 text-center">
          <div className="text-5xl font-bold">{r.completed ? 'done 🎉' : 'ended'}</div>
          <div className="text-xl tabular-nums text-dim">{clock(r.seconds)}</div>
          {amrap && <div className="text-2xl font-bold">{r.rounds} rounds</div>}
        </div>
      ) : (
        <div className="flex flex-1 flex-col items-center justify-center gap-2 text-center" role="timer" aria-label={`${phaseName(phase)}${phase.label ? `, ${phase.label}` : ''}`}>
          <div className="text-2xl font-bold uppercase tracking-wide">{pausedAt !== undefined ? 'paused' : phaseName(phase)}</div>
          {phase.label && <div className="max-w-full truncate text-3xl font-bold">{phase.label}</div>}
          <div className="text-[min(32vw,9rem)] font-bold leading-none tabular-nums">{clock(leftWhole)}</div>
          {sub && <div className="text-lg font-semibold opacity-80">{sub}</div>}
          {phases[pos.index + 1] && <div className="text-base opacity-75">{nextLine(phases[pos.index + 1])}</div>}
        </div>
      )}

      {!finished && amrap && (
        <div className="mb-3 flex items-stretch gap-2">
          <button
            type="button"
            aria-label="one round less"
            disabled={rounds === 0}
            onClick={() => setRounds((n) => Math.max(0, n - 1))}
            className="h-20 w-16 rounded-2xl border-2 border-current text-2xl font-bold disabled:opacity-30"
          >
            −
          </button>
          <button type="button" onClick={() => setRounds((n) => n + 1)} className="h-20 flex-1 rounded-2xl border-2 border-current text-2xl font-bold active:opacity-70">
            +1 round <span className="tabular-nums">({rounds})</span>
          </button>
        </div>
      )}

      <div className="mb-4 grid grid-cols-3 gap-2">
        {finished ? (
          <button type="button" onClick={() => onClose(r ?? null)} className="col-span-3 h-16 rounded-2xl bg-ink text-xl font-bold text-on-ink">
            {doneLabel}
          </button>
        ) : (
          <>
            <button type="button" onClick={end} className="h-16 rounded-2xl border-2 border-current text-lg font-bold">
              {confirmEnd ? 'tap to end' : 'end'}
            </button>
            {pausedAt !== undefined ? (
              <button type="button" onClick={resume} className="h-16 rounded-2xl bg-ink text-lg font-bold text-on-ink">
                ▶ resume
              </button>
            ) : (
              <button type="button" onClick={pause} className="h-16 rounded-2xl border-2 border-current text-lg font-bold">
                ❚❚ pause
              </button>
            )}
            <button type="button" onClick={skip} className="h-16 rounded-2xl border-2 border-current text-lg font-bold">
              skip ›
            </button>
          </>
        )}
      </div>
    </div>,
    document.body,
  );
}
