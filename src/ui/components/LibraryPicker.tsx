import { useLiveQuery } from 'dexie-react-hooks';
import { useMemo, useState } from 'react';
import { queueContribution, readShared } from '../../db/library';
import { emptyHowToDraft, parseHowToDraft, type HowToDraft } from '../../domain/howto';
import { canReport } from '../../domain/report';
import { ReportProblem } from '../Report';
import { HowToFields, HowToSheet, howToEntry } from '../howto';
import {
  EQUIPMENT,
  LIBRARY_LIMITS,
  MUSCLES,
  findInLibrary,
  libraryKey,
  isValidLibraryName,
  mainMuscles,
  mergeLibrary,
  pickMains,
  pickMuscles,
  searchLibrary,
  type Equipment,
  type LibraryEntry,
  type MusclePick,
  type SharedEntry,
} from '../../domain/library';
import type { Metric } from '../../domain/types';
import { syncConfigured } from '../../sync/config';
import { useSyncStatus } from '../../sync/status';
import { cx } from '../format';
import { inputCls } from './ui';

/** Built-in and shared exercises, one per name. */
export function useLibrary(): (LibraryEntry | SharedEntry)[] {
  const shared = useLiveQuery(readShared, []);
  return useMemo(() => mergeLibrary(shared ?? []), [shared]);
}

const METRIC_LABEL: Record<Metric, string> = { weight_reps: 'weight × reps', reps_only: 'reps', time: 'time', interval: 'timer' };

export const describeEntry = (e: LibraryEntry): string => [e.muscles.slice(0, 3).join(', '), e.equipment.slice(0, 2).join(', ')].filter(Boolean).join(' · ');

/**
 * A name box that suggests exercises from the library as you type. Picking one fills the name
 * (and lets the form take its metric). Anything can still be typed.
 */
export function NameField({
  value,
  onChange,
  onPick,
  autoFocus,
  label = 'name',
  metric,
  done,
  onPickDone,
  onHowTo,
}: {
  value: string;
  onChange: (name: string) => void;
  onPick?: (e: LibraryEntry) => void;
  autoFocus?: boolean;
  label?: string;
  /** Only suggest exercises logged this way. */
  metric?: Metric;
  /** Exercises done before in this space that match what's typed, offered first with a note. */
  done?: { name: string; metric: Metric; note: string }[];
  onPickDone?: (d: { name: string; metric: Metric }) => void;
  /** When already inside a sheet, open the how-to in-place instead of stacking a second sheet. */
  onHowTo?: (name: string) => void;
}) {
  const [showHowTo, setShowHowTo] = useState(false);
  const all = useLibrary();
  const library = metric ? all.filter((e) => e.metric === metric) : all;
  const match = findInLibrary(value, all);
  // Typing an alias ("rdl") still offers the proper name until it's picked.
  const exact = match && libraryKey(match.name) === libraryKey(value);
  const matchHasHowTo = exact && howToEntry(match.name, all) !== undefined;
  const doneNow = (done ?? []).filter((d) => libraryKey(d.name) !== libraryKey(value)).slice(0, 3);
  const doneKeys = new Set(doneNow.map((d) => libraryKey(d.name)));
  const suggestions = exact ? [] : searchLibrary(value, library, 5).filter((e) => !doneKeys.has(libraryKey(e.name)));
  return (
    <div className="flex flex-col gap-1">
      <input
        className={inputCls}
        aria-label={label}
        value={value}
        autoFocus={autoFocus}
        autoComplete="off"
        onChange={(e) => onChange(e.target.value)}
        placeholder="search or type a name"
      />
      {exact && (
        <div className="flex flex-wrap items-baseline gap-x-1 text-sm text-dim">
          <span>
            {describeEntry(match) || 'in the exercise library'}
            {'status' in match && match.status === 'pending' && ' · waiting for review'}
          </span>
          {matchHasHowTo && (
            <>
              <span aria-hidden>·</span>
              <button
                type="button"
                onClick={() => (onHowTo ? onHowTo(match.name) : setShowHowTo(true))}
                className="font-semibold text-ink underline underline-offset-4"
              >
                how to ›
              </button>
            </>
          )}
        </div>
      )}
      {/* With a how-to, the link is under it. */}
      {exact && !matchHasHowTo && canReport(match) && <ReportProblem about={match} />}
      {matchHasHowTo && !onHowTo && <HowToSheet open={showHowTo} onClose={() => setShowHowTo(false)} name={match.name} />}
      {value.trim() && doneNow.length > 0 && (
        <ul aria-label="done before" className="divide-y divide-line overflow-hidden rounded-xl border border-line">
          {doneNow.map((d) => (
            <li key={d.name}>
              <button type="button" className="flex w-full flex-col px-3 py-2 text-left active:bg-raised" onClick={() => (onChange(d.name), onPickDone?.(d))}>
                <span className="font-semibold">{d.name}</span>
                <span className="truncate text-sm text-dim">↺ {d.note}</span>
              </button>
            </li>
          ))}
        </ul>
      )}
      <Suggestions entries={suggestions} label="suggestions" onPick={(s) => (onChange(s.name), onPick?.(s))} />
    </div>
  );
}

/** A list of library exercises to pick from. */
export function Suggestions({ entries, label, onPick }: { entries: LibraryEntry[]; label: string; onPick: (e: LibraryEntry) => void }) {
  if (entries.length === 0) return null;
  return (
    <ul aria-label={label} className="divide-y divide-line overflow-hidden rounded-xl border border-line">
      {entries.map((s) => (
        <li key={s.name}>
          <button type="button" className="flex w-full items-baseline gap-2 px-3 py-2.5 text-left active:bg-raised" onClick={() => onPick(s)}>
            <span className="font-semibold">{s.name}</span>
            <span className="min-w-0 flex-1 truncate text-right text-sm text-dim">{'status' in s && s.status === 'pending' ? 'waiting for review' : METRIC_LABEL[s.metric]}</span>
          </button>
        </li>
      ))}
    </ul>
  );
}

function Chips<T extends string>({ label, options, value, onChange, max }: { label: string; options: readonly T[]; value: T[]; onChange: (v: T[]) => void; max: number }) {
  return (
    <div role="group" aria-label={label} className="flex flex-wrap gap-1.5">
      {options.map((o) => {
        const on = value.includes(o);
        return (
          <button
            key={o}
            type="button"
            aria-pressed={on}
            disabled={!on && value.length >= max}
            onClick={() => onChange(on ? value.filter((x) => x !== o) : [...value, o])}
            className={cx('h-9 rounded-full border px-3 text-sm font-semibold disabled:opacity-40', on ? 'border-ink bg-ink text-on-ink' : 'border-line text-dim')}
          >
            {o}
          </button>
        );
      })}
    </div>
  );
}

/** The muscles an exercise works and, once there are two, which of them are main ones. */
export function MusclePicker({ value, onChange }: { value: MusclePick; onChange: (v: MusclePick) => void }) {
  // "shoulders" is only for exercises already tagged with it: new ones say which part.
  const options = MUSCLES.filter((m) => m !== 'shoulders' || value.muscles.includes(m));
  return (
    <>
      <Chips label="muscles" options={options} value={value.muscles} max={LIBRARY_LIMITS.muscles} onChange={(muscles) => onChange(pickMuscles(value, muscles))} />
      {value.muscles.length > 1 && (
        <>
          <span className="mt-1 text-sm font-semibold text-dim">main ones (a set counts in full for these, half for the rest)</span>
          <Chips
            label="main muscles"
            options={MUSCLES.filter((m) => value.muscles.includes(m))}
            value={mainMuscles(value)}
            max={LIBRARY_LIMITS.muscles}
            onChange={(main) => onChange(pickMains(value, main))}
          />
        </>
      )}
    </>
  );
}

export interface ShareChoice extends MusclePick {
  share: boolean;
  equipment: Equipment[];
  howtoDraft: HowToDraft;
}

export const defaultShare = (): ShareChoice => ({ share: true, muscles: [], equipment: [], howtoDraft: emptyHowToDraft() });

/** Whether a new name can be offered to the shared library: signed in, a sane name, not already in it. */
export function useCanShare(name: string): boolean {
  const status = useSyncStatus();
  const library = useLibrary();
  return syncConfigured() && Boolean(status.email) && isValidLibraryName(name) && !findInLibrary(name, library);
}

/** "Add to the shared exercise library" (on by default), with optional muscles, equipment, and how-to. */
export function ShareToLibrary({ value, onChange }: { value: ShareChoice; onChange: (v: ShareChoice) => void }) {
  const [showHowTo, setShowHowTo] = useState(false);
  return (
    <section aria-label="shared exercise library" className="flex flex-col gap-3 rounded-xl border border-line p-3">
      <label className="flex items-center gap-3">
        <input type="checkbox" className="h-5 w-5" checked={value.share} onChange={(e) => onChange({ ...value, share: e.target.checked })} />
        <span>
          <span className="block font-semibold">add to the shared exercise library</span>
          <span className="text-sm text-dim">others see it after review. only the name, how it's logged and what you pick below are shared, never your sets or who added it.</span>
        </span>
      </label>
      {value.share && (
        <>
          <div className="flex flex-col gap-1.5">
            <span className="text-sm font-semibold text-dim">muscles worked (optional)</span>
            <MusclePicker value={value} onChange={(muscles) => onChange({ ...value, ...muscles })} />
          </div>
          <div className="flex flex-col gap-1.5">
            <span className="text-sm font-semibold text-dim">equipment (optional)</span>
            <Chips label="equipment" options={EQUIPMENT} value={value.equipment} max={4} onChange={(equipment) => onChange({ ...value, equipment })} />
          </div>
          <div className="flex flex-col gap-2">
            <button
              type="button"
              aria-expanded={showHowTo}
              onClick={() => setShowHowTo((o) => !o)}
              className="flex min-h-11 items-center justify-between text-left text-sm font-semibold text-dim"
            >
              <span>add a how-to (optional)</span>
              <span aria-hidden>{showHowTo ? '⌄' : '›'}</span>
            </button>
            {showHowTo && (
              <HowToFields
                value={value.howtoDraft}
                onChange={(howtoDraft) => onChange({ ...value, howtoDraft })}
                help="everyone will see this once it's approved. write it in your own words."
              />
            )}
          </div>
        </>
      )}
    </section>
  );
}

export { Chips };

/** Queues the suggestion and nudges sync to send it. Never blocks or fails the add itself. */
export function contribute(name: string, metric: Metric, choice: ShareChoice): void {
  // Timers aren't exercises: they never go to the shared library.
  if (!choice.share || metric === 'interval') return;
  const { howto } = parseHowToDraft(choice.howtoDraft);
  void queueContribution({ name, metric, muscles: choice.muscles, mains: choice.mains, equipment: choice.equipment, ...(howto ? { howto } : {}) })
    .then(() => import('../../sync/runner'))
    .then((m) => m.refreshLibrary())
    .catch((e: unknown) => console.warn('library suggestion not sent yet', e));
}
