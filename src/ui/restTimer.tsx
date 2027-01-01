import { useEffect, useState, useSyncExternalStore } from 'react';

interface RestState {
  endAt: number;
  total: number;
  label: string;
  /** Set once the alarm fired, so it only fires once. */
  fired: boolean;
  /** While the workout is paused: ms that were left. */
  pausedLeft?: number;
}

let state: RestState | null = null;
const listeners = new Set<() => void>();
const emit = () => listeners.forEach((l) => l());

let audio: AudioContext | undefined;

export const clock = (secs: number): string => `${Math.floor(secs / 60)}:${String(Math.max(0, secs) % 60).padStart(2, '0')}`;

/** Must run inside a tap handler: iOS only allows audio that a gesture unlocked. */
export function unlockAudio(): void {
  try {
    audio ??= new AudioContext();
    if (audio.state === 'suspended') void audio.resume();
  } catch {
    // no audio support; vibration/visual still work
  }
}

export function beep(times = 3): void {
  navigator.vibrate?.([200, 100, 200, 100, 200]);
  const ctx = audio;
  if (!ctx) return;
  for (let i = 0; i < times; i++) {
    const t = ctx.currentTime + i * 0.3;
    const osc = ctx.createOscillator();
    const gain = ctx.createGain();
    osc.frequency.value = 880;
    gain.gain.setValueAtTime(0.0001, t);
    gain.gain.exponentialRampToValueAtTime(0.4, t + 0.01);
    gain.gain.exponentialRampToValueAtTime(0.0001, t + 0.2);
    osc.connect(gain).connect(ctx.destination);
    osc.start(t);
    osc.stop(t + 0.21);
  }
}

/** Short beeps (no vibration): `freq` Hz, `ms` long, `times` in a row. For interval timers. */
export function tone(freq: number, ms: number, times = 1): void {
  const ctx = audio;
  if (!ctx) return;
  for (let i = 0; i < times; i++) {
    const t = ctx.currentTime + i * (ms / 1000 + 0.08);
    const osc = ctx.createOscillator();
    const gain = ctx.createGain();
    osc.frequency.value = freq;
    gain.gain.setValueAtTime(0.0001, t);
    gain.gain.exponentialRampToValueAtTime(0.4, t + 0.01);
    gain.gain.exponentialRampToValueAtTime(0.0001, t + ms / 1000);
    osc.connect(gain).connect(ctx.destination);
    osc.start(t);
    osc.stop(t + ms / 1000 + 0.01);
  }
}

export function startRest(seconds: number, label: string): void {
  if (seconds <= 0) return;
  state = { endAt: Date.now() + seconds * 1000, total: seconds, label, fired: false };
  emit();
}

export function adjustRest(delta: number): void {
  if (!state) return;
  state = { ...state, endAt: state.endAt + delta * 1000, total: Math.max(1, state.total + delta), fired: false };
  emit();
}

/** Pausing the workout pauses its rest too. */
export function pauseRest(): void {
  if (!state || state.pausedLeft !== undefined) return;
  state = { ...state, pausedLeft: Math.max(0, state.endAt - Date.now()) };
  emit();
}

export function resumeRest(): void {
  if (state?.pausedLeft === undefined) return;
  state = { ...state, endAt: Date.now() + state.pausedLeft, pausedLeft: undefined };
  emit();
}

export function stopRest(): void {
  state = null;
  emit();
}

function useRest(): RestState | null {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l);
      return () => listeners.delete(l);
    },
    () => state,
  );
}

export function RestTimerBar() {
  const rest = useRest();
  const [, tick] = useState(0);
  useEffect(() => {
    if (!rest || rest.pausedLeft !== undefined) return;
    const id = setInterval(() => tick((n) => n + 1), 250);
    return () => clearInterval(id);
  }, [rest]);
  const paused = rest?.pausedLeft !== undefined;
  const left = rest ? Math.ceil((rest.pausedLeft ?? rest.endAt - Date.now()) / 1000) : 0;
  useEffect(() => {
    if (!rest || paused || left > 0 || rest.fired) return;
    state = { ...rest, fired: true };
    beep();
    emit();
    const id = setTimeout(stopRest, 4000);
    return () => clearTimeout(id);
  }, [rest, left, paused]);
  if (!rest) return null;
  const done = left <= 0;
  const pct = Math.min(100, Math.max(0, (1 - left / rest.total) * 100));
  return (
    <div className="fixed inset-x-0 bottom-16 z-30 mb-[env(safe-area-inset-bottom)] px-3 pb-2" role="timer" aria-label="rest timer">
      <div className={`mx-auto max-w-md overflow-hidden rounded-2xl border ${done ? 'border-hit bg-hit text-on-hit' : 'border-line bg-raised'}`}>
        <div className="h-1 bg-base/30">
          <div className="h-full bg-hit" style={{ width: `${pct}%` }} />
        </div>
        <div className="flex items-center gap-2 px-3 py-2 short:flex-wrap short:gap-x-0 short:py-1">
          <div className="min-w-0 flex-1 short:basis-auto narrow:basis-full">
            <div className="short:truncate text-xs font-semibold uppercase tracking-wide opacity-70">{done ? 'rest over' : paused ? `rest paused · ${rest.label}` : `rest · ${rest.label}`}</div>
            <div className="text-3xl font-bold tabular-nums">{done ? 'go' : clock(left)}</div>
          </div>
          {!done && !paused && (
            <>
              <button type="button" onClick={() => adjustRest(-15)} className="h-12 rounded-xl px-3 font-bold active:bg-pressed short:px-1.5 narrow:flex-1 narrow:px-0 narrow:text-[min(1em,7vw)]">
                −15
              </button>
              <button type="button" onClick={() => adjustRest(15)} className="h-12 rounded-xl px-3 font-bold active:bg-pressed short:px-1.5 narrow:flex-1 narrow:px-0 narrow:text-[min(1em,7vw)]">
                +15
              </button>
            </>
          )}
          <button type="button" aria-label={done ? "dismiss rest timer" : "skip rest"} onClick={stopRest} className="h-12 rounded-xl px-3 font-bold active:bg-pressed short:px-1.5 narrow:flex-1 narrow:px-0 narrow:text-[min(1em,7vw)]">
            {done ? 'ok' : 'skip'}
          </button>
        </div>
      </div>
    </div>
  );
}
