import { useEffect, useState, type ComponentType } from 'react';
import {
  HOWTO_LIMITS,
  demoUrl,
  draftLines,
  parseHowTo,
  parseHowToDraft,
  type HowTo as HowToData,
  type HowToDraft,
  type HowToSection,
} from '../domain/howto';
import { findInLibrary, libraryKey, mainMuscles, type LibraryEntry, type SharedEntry } from '../domain/library';
import { useLibrary } from './components/LibraryPicker';
import { BottomSheet, Button, inputCls } from './components/ui';

type ExerciseAnimationComponent = ComponentType<{ entry: LibraryEntry | SharedEntry }>;
let animComponentPromise: Promise<ExerciseAnimationComponent | null> | null = null;
let loadedAnimComponent: ExerciseAnimationComponent | null = null;

function loadAnimComponent(): Promise<ExerciseAnimationComponent | null> {
  if (loadedAnimComponent) return Promise.resolve(loadedAnimComponent);
  if (!animComponentPromise) {
    animComponentPromise = import('./exerciseAnimation')
      .then((m) => {
        loadedAnimComponent = m.ExerciseAnimation;
        return loadedAnimComponent;
      })
      .catch(() => {
        animComponentPromise = null;
        return null;
      });
  }
  return animComponentPromise;
}

/** Loads the opt-in demo player lazily; isolated from text how-tos so any load error is invisible. */
function LazyExerciseAnimation({ entry }: { entry: LibraryEntry }) {
  const [Comp, setComp] = useState<ExerciseAnimationComponent | null>(() => loadedAnimComponent);
  useEffect(() => {
    if (Comp) return;
    let cancelled = false;
    void loadAnimComponent().then((c) => {
      if (!cancelled && c) setComp(() => c);
    });
    return () => {
      cancelled = true;
    };
  }, [Comp]);
  return Comp ? <Comp entry={entry} /> : null;
}

/*
 * Exercise how-tos on screen: lazily imports src/data/howtos/howtos.json into its own chunk
 * (precached for offline) only when a how-to is opened. Every built-in catalog entry has a
 * how-to (enforced by howtos.test.ts), so checking availability adds zero bytes to the main chunk.
 */

let chunkPromise: Promise<Record<string, HowToData>> | null = null;
let loadedHowTos: Record<string, HowToData> | null = null;

/** Lazily loads the built-in how-tos chunk, caching the resolved map for the session. */
export function loadBuiltInHowTos(): Promise<Record<string, HowToData>> {
  if (loadedHowTos) return Promise.resolve(loadedHowTos);
  if (!chunkPromise) {
    chunkPromise = import('../data/howtos/howtos.json')
      .then((mod) => {
        const map: Record<string, HowToData> = {};
        const raw = mod.default?.howtos ?? {};
        for (const [k, v] of Object.entries(raw)) {
          const parsed = parseHowTo(v);
          if (parsed) map[k] = parsed;
        }
        loadedHowTos = map;
        return map;
      })
      .catch((err: unknown) => {
        // Clear so "try again" can retry the dynamic import.
        chunkPromise = null;
        throw err;
      });
  }
  return chunkPromise;
}

/** Resolves the library entry for `name` if it has a how-to (built-in or shared). */
export function howToEntry(name: string, entries: (LibraryEntry | SharedEntry)[]): LibraryEntry | SharedEntry | undefined {
  const entry = findInLibrary(name, entries);
  if (!entry) return undefined;
  if (!('status' in entry)) return entry;
  return entry.howto ? entry : undefined;
}

/** True when `name` resolves to a library entry that has a how-to, without loading the chunk. */
export function useHasHowTo(name: string): boolean {
  const library = useLibrary();
  return howToEntry(name, library) !== undefined;
}

/** Loads the how-to for `name` on demand (e.g. when tapping "use the how-to's cues"). */
export async function fetchHowTo(name: string, entries: (LibraryEntry | SharedEntry)[]): Promise<HowToData | undefined> {
  const entry = howToEntry(name, entries);
  if (!entry) return undefined;
  if ('howto' in entry && entry.howto) return entry.howto;
  const map = await loadBuiltInHowTos();
  return map[libraryKey(entry.name)];
}

export interface HowToState {
  entry?: LibraryEntry | SharedEntry;
  howto?: HowToData;
  loading: boolean;
  error: boolean;
  retry: () => void;
}

/**
 * Resolves a how-to for `name`. When `active` is false, checks availability from the library
 * without triggering the lazy chunk import.
 */
export function useHowTo(name: string, active = true): HowToState {
  const library = useLibrary();
  const entry = howToEntry(name, library);
  const key = entry ? libraryKey(entry.name) : undefined;
  const sharedHowTo = entry && 'howto' in entry ? entry.howto : undefined;

  const [attempt, setAttempt] = useState(0);
  const [map, setMap] = useState<Record<string, HowToData> | null>(() => loadedHowTos);
  const [error, setError] = useState(false);

  const needsBuiltIn = active && Boolean(key && !sharedHowTo);

  useEffect(() => {
    if (!needsBuiltIn || map) return;
    let cancelled = false;
    setError(false);
    loadBuiltInHowTos()
      .then((m) => {
        if (!cancelled) setMap(m);
      })
      .catch(() => {
        if (!cancelled) setError(true);
      });
    return () => {
      cancelled = true;
    };
  }, [needsBuiltIn, map, attempt]);

  const howto = sharedHowTo ?? (key && map ? map[key] : undefined);
  const loading = needsBuiltIn && !howto && !error;

  return {
    entry,
    howto,
    loading,
    error: needsBuiltIn && error,
    retry: () => {
      setError(false);
      setAttempt((n) => n + 1);
    },
  };
}

const headingCls = 'text-xs font-semibold uppercase tracking-wide text-dim';

/** Renders a loaded how-to as plain-text lists, muscles worked, demo link (built-ins only), and guidance footer. */
export function HowTo({ entry, howto }: { entry: LibraryEntry | SharedEntry; howto: HowToData }) {
  const main = mainMuscles(entry);
  const also = entry.muscles.slice(main.length);
  const isBuiltIn = !('status' in entry);
  return (
    <div className="flex flex-col gap-3 text-sm">
      {'status' in entry && entry.status === 'pending' && <div className="text-xs text-dim">waiting for review</div>}
      {howto.setup.length > 0 && (
        <div className="flex flex-col gap-1">
          <span className={headingCls}>set up</span>
          <ul className="flex flex-col gap-1">
            {howto.setup.map((line, i) => (
              <li key={i} className="whitespace-pre-wrap break-words">
                {line}
              </li>
            ))}
          </ul>
        </div>
      )}
      {howto.steps.length > 0 && (
        <div className="flex flex-col gap-1">
          <span className={headingCls}>do it</span>
          <ol className="flex flex-col gap-1">
            {howto.steps.map((line, i) => (
              <li key={i} className="flex gap-2">
                <span className="w-4 shrink-0 font-semibold tabular-nums text-dim">{i + 1}</span>
                <span className="min-w-0 flex-1 whitespace-pre-wrap break-words">{line}</span>
              </li>
            ))}
          </ol>
        </div>
      )}
      {isBuiltIn && <LazyExerciseAnimation entry={entry} />}
      {howto.cues.length > 0 && (
        <div className="flex flex-col gap-1">
          <span className={headingCls}>cues</span>
          <ul className="flex flex-col gap-1">
            {howto.cues.map((line, i) => (
              <li key={i} className="flex gap-2">
                <span aria-hidden className="text-dim">
                  •
                </span>
                <span className="min-w-0 flex-1 whitespace-pre-wrap break-words">{line}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {howto.mistakes.length > 0 && (
        <div className="flex flex-col gap-1">
          <span className={headingCls}>mistakes</span>
          <ul className="flex flex-col gap-1">
            {howto.mistakes.map((line, i) => (
              <li key={i} className="flex gap-2">
                <span aria-hidden className="text-dim">
                  •
                </span>
                <span className="min-w-0 flex-1 whitespace-pre-wrap break-words">{line}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {entry.muscles.length > 0 && (
        <div className="flex flex-col gap-1">
          <span className={headingCls}>works</span>
          <p className="break-words text-dim">
            mainly {main.join(', ')}
            {also.length > 0 && ` · also ${also.join(', ')}`}
          </p>
        </div>
      )}
      {isBuiltIn && (
        <a
          href={demoUrl(entry.name)}
          target="_blank"
          rel="noopener noreferrer"
          className="inline-flex min-h-11 items-center font-semibold text-ink underline underline-offset-4"
        >
          search for a demo ↗
        </a>
      )}
      <p className="text-xs text-dim">general guidance; your trainer&apos;s notes come first.</p>
    </div>
  );
}

/** Renders loading, error, or the loaded HowTo for `name`. */
export function HowToBody({ name }: { name: string }) {
  const { entry, howto, loading, error, retry } = useHowTo(name, true);
  if (error) {
    return (
      <div className="flex flex-col gap-2">
        <p className="text-sm text-dim">couldn&apos;t load the how-to.</p>
        <Button size="sm" onClick={retry}>
          try again
        </Button>
      </div>
    );
  }
  if (loading) return <p className="text-sm text-dim">loading…</p>;
  if (!entry || !howto) return null;
  return <HowTo entry={entry} howto={howto} />;
}

/** A bottom sheet displaying an exercise's how-to. */
export function HowToSheet({ open, onClose, name }: { open: boolean; onClose: () => void; name: string }) {
  const library = useLibrary();
  const entry = howToEntry(name, library);
  const title = `how to · ${entry?.name ?? name}`;
  return (
    <BottomSheet open={open} onClose={onClose} title={title}>
      {open && <HowToBody name={name} />}
    </BottomSheet>
  );
}

// Session-only memory for Logger disclosure open/closed state, keyed by historyKey.
const sessionOpen = new Set<string>();

/**
 * Logger disclosure row: closed by default so set rows don't shift, opens inline so it can stay
 * open while logging, and remembers open/closed per exercise for this session only.
 */
export function HowToDisclosure({ name, sessionKey }: { name: string; sessionKey: string }) {
  const has = useHasHowTo(name);
  const [open, setOpen] = useState(() => sessionOpen.has(sessionKey));
  if (!has) return null;
  const toggle = () => {
    setOpen((prev) => {
      const next = !prev;
      if (next) sessionOpen.add(sessionKey);
      else sessionOpen.delete(sessionKey);
      return next;
    });
  };
  return (
    <section aria-label="how to" className="rounded-2xl border border-line bg-panel">
      <button
        type="button"
        aria-expanded={open}
        onClick={toggle}
        className="flex h-11 w-full items-center justify-between px-3 text-left text-sm font-semibold text-dim active:bg-raised"
      >
        <span>how to</span>
        <span aria-hidden>{open ? '⌄' : '›'}</span>
      </button>
      {open && (
        <div className="border-t border-line px-3 py-3">
          <HowToBody name={name} />
        </div>
      )}
    </section>
  );
}

/**
 * Exercise page card: collapsed to its first cue line with "more ›"; tap expands in place.
 */
export function HowToCard({ name }: { name: string }) {
  const [open, setOpen] = useState(false);
  const { entry, howto, loading, error, retry } = useHowTo(name, true);
  if (!entry) return null;
  const preview = howto?.cues[0] ?? howto?.steps[0];
  return (
    <section aria-label="how to" className="flex flex-col gap-2 rounded-2xl border border-line p-3">
      <button
        type="button"
        aria-expanded={open}
        onClick={() => setOpen((o) => !o)}
        className="flex min-h-11 w-full flex-col justify-center gap-0.5 text-left"
      >
        <div className="flex w-full items-baseline justify-between gap-2">
          <span className="text-sm font-semibold uppercase tracking-wide text-dim">how to</span>
          <span className="text-sm font-semibold text-dim">{open ? 'less ⌄' : 'more ›'}</span>
        </div>
        {!open && preview && <span className="truncate text-sm text-ink">{preview}</span>}
        {!open && loading && <span className="text-sm text-dim">loading…</span>}
      </button>
      {open && error && (
        <div className="flex flex-col gap-2">
          <p className="text-sm text-dim">couldn&apos;t load the how-to.</p>
          <Button size="sm" onClick={retry}>
            try again
          </Button>
        </div>
      )}
      {open && loading && <p className="text-sm text-dim">loading…</p>}
      {open && howto && <HowTo entry={entry} howto={howto} />}
    </section>
  );
}

const DRAFT_FIELDS: { key: HowToSection; label: string; placeholder: string; rows: number }[] = [
  { key: 'setup', label: 'set up', placeholder: 'where you stand or sit, grip, station setup (one per line)', rows: 2 },
  { key: 'steps', label: 'do it', placeholder: 'the movement, one line per step', rows: 3 },
  { key: 'cues', label: 'cues', placeholder: 'short reminders, one per line', rows: 2 },
  { key: 'mistakes', label: 'mistakes', placeholder: 'common mistakes and how to fix them, one per line', rows: 2 },
];

/** Four small textareas (setup, steps, cues, mistakes) with line/character counters and validation. */
export function HowToFields({ value, onChange, help }: { value: HowToDraft; onChange: (next: HowToDraft) => void; help?: string }) {
  const { error, total } = parseHowToDraft(value);
  return (
    <div className="flex flex-col gap-2.5">
      {help && <p className="text-xs text-dim">{help}</p>}
      {DRAFT_FIELDS.map((f) => {
        const count = draftLines(value[f.key]).length;
        const max = HOWTO_LIMITS[f.key];
        return (
          <label key={f.key} className="flex flex-col gap-1">
            <span className="flex items-baseline justify-between gap-2 text-xs font-semibold uppercase tracking-wide text-dim">
              <span>{f.label}</span>
              <span className={count > max ? 'text-bad' : undefined}>
                {count}/{max} lines
              </span>
            </span>
            <textarea
              rows={f.rows}
              aria-label={`how-to ${f.label}`}
              className={`${inputCls} h-auto py-2 text-sm`}
              placeholder={f.placeholder}
              value={value[f.key]}
              onChange={(e) => onChange({ ...value, [f.key]: e.target.value })}
            />
          </label>
        );
      })}
      <div className="flex items-baseline justify-between gap-2 text-xs">
        <span className={error ? 'font-semibold text-bad' : 'text-dim'}>{error ?? 'one line per item, plain text, no links.'}</span>
        <span className={total > HOWTO_LIMITS.total ? 'font-semibold text-bad' : 'text-dim'}>
          {total}/{HOWTO_LIMITS.total}
        </span>
      </div>
    </div>
  );
}
