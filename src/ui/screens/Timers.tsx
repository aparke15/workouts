import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { deleteTimer, listTimers, saveTimer, updateAccountSettings } from '../../db/account';
import { undoable } from '../../db/undo';
import { describeTimer, isValidTimer, newBlock, single, timerSeconds, type IntervalTimer } from '../../domain/intervals';
import { COUNTDOWNS, type Countdown, type SavedTimer } from '../../domain/types';
import { LIMITS } from '../../domain/validate';
import { IntervalRunner } from '../components/IntervalRunner';
import { TimerEditor } from '../components/TimerEditor';
import { Button, Empty, Field, Header, Segmented, inputCls } from '../components/ui';
import { run, useAccountSettings } from '../hooks';
import { clock, unlockAudio } from '../restTimer';
import { showToast } from '../toast';

/*
 * Timers on their own, outside any program: quick tabata, EMOM and AMRAP, and timers you build
 * and save (they follow your account to every phone).
 */

const QUICK: { name: string; sub: string; timer: IntervalTimer }[] = [
  { name: 'tabata', sub: '20s on, 10s off × 8', timer: single(newBlock('tabata')) },
  { name: 'EMOM', sub: 'every minute × 10', timer: single(newBlock('emom')) },
  { name: 'AMRAP', sub: '10 minutes', timer: single(newBlock('amrap')) },
];

const NEW_HIIT: IntervalTimer = {
  blocks: [
    { kind: 'work', time: 40 },
    { kind: 'rest', time: 20 },
    { kind: 'work', time: 40 },
    { kind: 'rest', time: 20 },
  ],
  repeat: 3,
  restBetween: 60,
};

type Mode = { kind: 'list' } | { kind: 'edit'; name: string; timer: IntervalTimer; id?: string } | { kind: 'run'; name: string; timer: IntervalTimer; back: Mode };

export function CountdownSetting() {
  const s = useAccountSettings();
  if (!s) return null;
  return (
    <div className="flex flex-col gap-1.5">
      <span className="text-sm font-semibold">get-ready countdown</span>
      <Segmented<`${Countdown}`>
        label="get-ready countdown"
        value={`${s.countdown}`}
        onChange={(v) => run(updateAccountSettings({ countdown: Number(v) as Countdown }))}
        options={COUNTDOWNS.map((c) => ({ value: `${c}`, label: c === 0 ? 'off' : `${c}s` }))}
      />
      <span className="text-xs text-dim">before interval timers and timed sets start. rest starts straight away.</span>
    </div>
  );
}

export function TimersScreen() {
  const timers = useLiveQuery(listTimers, []);
  const settings = useAccountSettings();
  const [mode, setMode] = useState<Mode>({ kind: 'list' });

  const start = (name: string, timer: IntervalTimer, back: Mode) => {
    unlockAudio();
    setMode({ kind: 'run', name, timer, back });
  };

  if (mode.kind === 'run') {
    return <IntervalRunner timer={mode.timer} title={mode.name} countdown={settings?.countdown ?? 5} onClose={() => setMode(mode.back)} />;
  }
  if (mode.kind === 'edit') return <EditTimer mode={mode} onMode={setMode} onStart={start} />;

  return (
    <>
      <Header title="timers" back={{ name: 'today' }} />
      <main className="flex flex-col gap-5 p-4">
        <section aria-label="quick start" className="flex flex-col gap-2">
          <h2 className="text-sm font-semibold uppercase tracking-wide text-dim">quick start</h2>
          <div className="grid grid-cols-3 gap-2">
            {QUICK.map((q) => (
              <button
                key={q.name}
                type="button"
                onClick={() => setMode({ kind: 'edit', name: '', timer: q.timer })}
                className="flex flex-col items-start gap-1 rounded-2xl border border-line bg-panel p-3 text-left active:bg-pressed"
              >
                <span className="text-lg font-bold">{q.name}</span>
                <span className="text-xs text-dim">{q.sub}</span>
              </button>
            ))}
          </div>
        </section>

        <section aria-label="your timers" className="flex flex-col gap-2">
          <div className="flex items-baseline gap-2">
            <h2 className="flex-1 text-sm font-semibold uppercase tracking-wide text-dim">your timers</h2>
          </div>
          {timers && timers.length === 0 && <Empty>build a HIIT timer from blocks, or tweak a quick one, and save it here.</Empty>}
          {timers?.map((t) => (
            <SavedRow key={t.id} t={t} onStart={() => start(t.name, t.timer, { kind: 'list' })} onEdit={() => setMode({ kind: 'edit', name: t.name, timer: t.timer, id: t.id })} />
          ))}
          <Button onClick={() => setMode({ kind: 'edit', name: '', timer: NEW_HIIT })}>+ build a HIIT timer</Button>
        </section>

        <CountdownSetting />
      </main>
    </>
  );
}

function SavedRow({ t, onStart, onEdit }: { t: SavedTimer; onStart: () => void; onEdit: () => void }) {
  return (
    <div className="flex items-center gap-2 rounded-2xl border border-line bg-panel p-2 pl-4">
      <button type="button" onClick={onEdit} className="min-w-0 flex-1 py-1 text-left" aria-label={`edit ${t.name}`}>
        <span className="block truncate font-bold">{t.name}</span>
        <span className="block truncate text-sm text-dim">{describeTimer(t.timer)}</span>
      </button>
      <Button variant="primary" label={`start ${t.name}`} onClick={onStart}>
        ▶
      </Button>
    </div>
  );
}

function EditTimer({
  mode,
  onMode,
  onStart,
}: {
  mode: Extract<Mode, { kind: 'edit' }>;
  onMode: (m: Mode) => void;
  onStart: (name: string, timer: IntervalTimer, back: Mode) => void;
}) {
  const [name, setName] = useState(mode.name);
  const [timer, setTimer] = useState(mode.timer);
  const valid = isValidTimer(timer);
  const named = name.trim() !== '' && name.length <= LIMITS.name;
  const here: Mode = { ...mode, name, timer };
  const save = async () => {
    const id = await saveTimer(name, timer, mode.id);
    showToast(mode.id ? 'timer saved' : `${name.trim()} saved`);
    onMode({ kind: 'edit', name: name.trim(), timer, id });
  };
  return (
    <>
      <Header title={mode.id ? 'edit timer' : 'new timer'} sub={valid ? clock(timerSeconds(timer)) : undefined} onBack={() => onMode({ kind: 'list' })} />
      <main className="flex flex-col gap-4 p-4">
        <Button variant="hit" size="lg" disabled={!valid} onClick={() => onStart(name.trim() || describeTimer(timer), timer, here)}>
          ▶ start
        </Button>
        <Field label="name (to save it)">
          <input className={inputCls} value={name} maxLength={LIMITS.name} placeholder="e.g. friday finisher" onChange={(e) => setName(e.target.value)} />
        </Field>
        <TimerEditor value={timer} onChange={setTimer} />
        <div className="grid grid-cols-2 gap-2">
          <Button variant="ghost" onClick={() => onMode({ kind: 'list' })}>
            back to timers
          </Button>
          <Button variant="primary" disabled={!valid || !named} onClick={() => run(save())}>
            {mode.id ? 'save changes' : 'save'}
          </Button>
        </div>
        {mode.id && (
          <Button
            variant="danger"
            onClick={() => {
              const id = mode.id!;
              run(undoable(`${name.trim() || 'timer'} deleted`, () => deleteTimer(id)));
              onMode({ kind: 'list' });
            }}
          >
            delete timer
          </Button>
        )}
      </main>
    </>
  );
}
