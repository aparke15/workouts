import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { importedEntries } from '../../src/domain/catalog';
import { cuesAsNotes, HOWTO_FORMAT, parseHowTo, type HowTo } from '../../src/domain/howto';
import { BUILT_IN, findInLibrary, libraryKey, searchLibrary, similarTo, type Intensity, type LibraryEntry } from '../../src/domain/library';
import type { LibraryMetric } from '../../src/domain/types';

/*
 * The iPhone's offline exercise library (ios/README.md, "Offline exercise library"): the built-in
 * catalog and each exercise's coaching cues in one bundled file, plus the answers the web's own
 * search gives to a list of synthetic queries, for the Swift tests to match.
 *
 * Nothing here is typed in by hand: names, aliases, muscles and equipment come from
 * src/domain/library.ts, and cues from src/data/howtos/howtos.json.
 */

const ROOT = resolve(import.meta.dirname, '../..');
export const LIBRARY_PATH = resolve(ROOT, 'ios/WorkoutKit/Sources/WorkoutDomain/Resources/exercise-library.json');
export const GUIDES_PATH = resolve(ROOT, 'ios/WorkoutKit/Sources/WorkoutDomain/Resources/exercise-guides.json');
export const CASES_PATH = resolve(ROOT, 'ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/library-search.json');

export const LIBRARY_FORMAT = 'workout-guy/ios-exercise-library@1';
export const CASES_FORMAT = 'workout-guy/ios-library-cases@1';

/** A catalog entry as the phone reads it. */
export interface BundledEntry {
  name: string;
  aliases?: string[];
  related?: string[];
  metric: LibraryMetric;
  muscles: string[];
  stretch?: true;
  /** A jump, hop, bound or throw, and how hard it is. */
  plyometric?: Intensity;
  /** How many of `muscles` are main ones. 1 when left out. */
  mains?: number;
  equipment: string[];
  /** Hand-written in library.ts: wins ties in search and swaps. */
  curated?: true;
  cues: string[];
  /** Where the name falls among all names in alphabetical order (the web's last tie-break). */
  rank: number;
}

export interface SearchCase {
  query: string;
  metric?: LibraryMetric;
  limit: number;
  names: string[];
}

export interface Cases {
  format: typeof CASES_FORMAT;
  entries: number;
  curated: number;
  /** Typed text and the key it is matched under. */
  keys: [string, string][];
  /** A name and the catalog exercise it is, by name or alias. */
  find: [string, string | null][];
  search: SearchCase[];
  /** "Swap for today" suggestions for an exercise logged as `metric`. */
  swaps: { name: string; metric: string; names: string[] }[];
  /** An exercise's cues as starting notes. */
  notes: [string, string][];
}

/**
 * How many of the built-ins are hand-written. They come first, and unlike imported entries they
 * always carry an `aliases` key. Checked against the catalog's own split so a change there fails here.
 */
export function curatedCount(): number {
  const n = BUILT_IN.findIndex((x) => !Object.hasOwn(x, 'aliases'));
  const count = n < 0 ? BUILT_IN.length : n;
  const rest = importedEntries(BUILT_IN.slice(0, count));
  if (JSON.stringify(rest) !== JSON.stringify(BUILT_IN.slice(count))) throw new Error('could not tell hand-written entries from imported ones');
  return count;
}

function howTos(): Record<string, HowTo> {
  const raw = JSON.parse(readFileSync(resolve(ROOT, 'src/data/howtos/howtos.json'), 'utf8')) as { format: string; howtos: Record<string, unknown> };
  if (raw.format !== HOWTO_FORMAT) throw new Error('Unsupported exercise how-to format');
  const out: Record<string, HowTo> = {};
  for (const [k, v] of Object.entries(raw.howtos)) {
    const h = parseHowTo(v);
    if (h) out[k] = h;
  }
  return out;
}

// Load detailed instructions separately from picker data. Cues already ship in the library.
export function guidesText(): string {
  const how = howTos();
  const lines = BUILT_IN.map(({ name }) => {
    const key = libraryKey(name);
    const guide = how[key];
    if (!guide) throw new Error(`Missing or invalid exercise guide for ${name}`);
    const { setup, steps, mistakes } = guide;
    return `    ${JSON.stringify(key)}: ${JSON.stringify({ setup, steps, mistakes })}`;
  });
  return `{\n  "format": "workout-guy/ios-exercise-guides@1",\n  "guides": {\n${lines.join(',\n')}\n  }\n}\n`;
}

export function bundledEntries(): BundledEntry[] {
  const curated = curatedCount();
  const how = howTos();
  const sorted = BUILT_IN.map((x) => x.name).sort((a, b) => a.localeCompare(b, 'en'));
  const rank = new Map(sorted.map((n, i) => [n, i]));
  if (rank.size !== BUILT_IN.length) throw new Error('two built-in exercises share a name');
  return BUILT_IN.map((x, i) => ({
    name: x.name,
    ...(x.aliases?.length ? { aliases: x.aliases } : {}),
    ...(x.related?.length ? { related: x.related } : {}),
    metric: x.metric,
    muscles: x.muscles,
    ...(x.stretch ? { stretch: true as const } : {}),
    ...(x.plyometric ? { plyometric: x.plyometric } : {}),
    ...(x.mains === undefined || x.mains === 1 ? {} : { mains: x.mains }),
    equipment: x.equipment,
    ...(i < curated ? { curated: true as const } : {}),
    cues: how[libraryKey(x.name)]?.cues ?? [],
    rank: rank.get(x.name)!,
  }));
}

/** One entry per line, in catalog order: readable diffs. */
export function libraryText(entries: BundledEntry[] = bundledEntries()): string {
  return `{\n  "format": ${JSON.stringify(LIBRARY_FORMAT)},\n  "entries": [\n${entries.map((e) => `    ${JSON.stringify(e)}`).join(',\n')}\n  ]\n}\n`;
}

const METRICS: LibraryMetric[] = ['weight_reps', 'reps_only', 'time'];

// What someone might type: other spellings, capitals, stray spaces, several words in any order,
// half-typed names, names that are only "related", and text the catalog has never heard of.
const TYPED = [
  'cab', 'bench\ufeffpress', 'bench\u0085press',
  'row', 'Row', 'rdl', 'RDL', 'squat', 'sq', 'push up', 'PUSH-UP', 'pushups', 'push', '  bench   press ', 'press bench',
  'curl', 'split squat', 'lunges', 'calf', 'seated calf raise', 'leg raise', 'pull', 'pulldown', 'ohp', 'press', 'dumbbell press',
  'incline', 'fly', 'raise', 'deadlift', 'stiff leg', 'dead', 'ez-bar', 'ez bar', 'ez', 'bar', 'db', 'kb', 'run', 'bike', 'erg',
  'plank', 'side', 'hold', 'stretch', 'twist', 'jump', 'step up', 'step-up', 'hip', '90/90', '90', 'one arm', 'one-arm',
  't', 'a', 'x', 'zzz', 'made-up lift', 'squat zzz', '', '   ', 'é', 'Cable Row', 'cable\trow', "farmer's", 'curl (', 'sit up', 'sit-up',
];

/** Every typed word must appear, so a name's opening letters are what it looks like half-typed. */
const prefixes = (name: string): string[] => [3, 5, 8, 12].filter((n) => n < name.length).map((n) => name.slice(0, n));

export function cases(): Cases {
  const curated = curatedCount();
  const hand = BUILT_IN.slice(0, curated);
  const imported = BUILT_IN.slice(curated);
  const every = <T>(xs: T[], n: number): T[] => xs.filter((_, i) => i % n === 0);
  const names = (xs: LibraryEntry[]): string[] => xs.map((x) => x.name);

  const search: SearchCase[] = [];
  const seen = new Set<string>();
  const ask = (query: string, limit: number, metric?: LibraryMetric) => {
    const id = JSON.stringify([query, limit, metric]);
    if (seen.has(id)) return;
    seen.add(id);
    const from = metric ? BUILT_IN.filter((x) => x.metric === metric) : BUILT_IN;
    search.push({ query, ...(metric ? { metric } : {}), limit, names: names(searchLibrary(query, from, limit)) });
  };
  for (const q of TYPED) {
    ask(q, 6);
    for (const m of METRICS) ask(q, 5, m);
  }
  for (const x of hand) {
    for (const n of [x.name, ...(x.aliases ?? []), ...(x.related ?? [])]) ask(n, 6);
    for (const p of prefixes(x.name)) ask(p, 5, x.metric);
  }
  for (const x of every(imported, 7)) {
    ask(x.name, 5);
    ask(x.name.toUpperCase(), 3, x.metric);
  }

  const swaps: Cases['swaps'] = [];
  const swap = (name: string, metric: string) =>
    swaps.push({ name, metric, names: names(similarTo(name, BUILT_IN).filter((e) => e.metric === metric).slice(0, 5)) });
  for (const x of hand) swap(x.name, x.metric);
  for (const x of every(imported, 10)) swap(x.name, x.metric);
  for (const x of every(hand, 6)) for (const a of x.aliases ?? []) swap(a.toUpperCase(), x.metric);
  // Jumps are only offered for jumps, whichever way round.
  for (const n of ['depth jump', 'trap bar jump', 'hack squat', 'pistol squat', 'bodyweight calf raise']) swap(n, findInLibrary(n, BUILT_IN)!.metric);
  // Logged another way than the catalog says, a timer, and names that aren't in the catalog.
  swap('plank', 'weight_reps');
  swap('bench press', 'reps_only');
  swap('bench press', 'interval');
  swap('made-up lift', 'weight_reps');
  swap('curl', 'weight_reps');
  swap('', 'weight_reps');

  const lookups = [...TYPED, ...every(hand, 3).flatMap((x) => [x.name, ...(x.aliases ?? []), ...(x.related ?? [])]), ...names(every(imported, 25))];
  const how = howTos();
  const noted = [...every(hand, 4), ...every(imported, 60)];

  return {
    format: CASES_FORMAT,
    entries: BUILT_IN.length,
    curated,
    keys: [...new Set([...TYPED, ' Mixed   CASE\nname ', 'Chin-Up', 'ÉPAULÉ'])].map((s) => [s, libraryKey(s)]),
    find: [...new Set(lookups)].map((s) => [s, findInLibrary(s, BUILT_IN)?.name ?? null]),
    search,
    swaps,
    notes: noted.flatMap((x): [string, string][] => {
      const h = how[libraryKey(x.name)];
      return h ? [[x.name, cuesAsNotes(h)]] : [];
    }),
  };
}

/** One case per line. */
export function casesText(c: Cases = cases()): string {
  const list = (key: string, rows: unknown[]) => `  ${JSON.stringify(key)}: [\n${rows.map((r) => `    ${JSON.stringify(r)}`).join(',\n')}\n  ]`;
  return [
    '{',
    `  "format": ${JSON.stringify(c.format)},`,
    `  "entries": ${c.entries},`,
    `  "curated": ${c.curated},`,
    `${list('keys', c.keys)},`,
    `${list('find', c.find)},`,
    `${list('search', c.search)},`,
    `${list('swaps', c.swaps)},`,
    list('notes', c.notes),
    '}',
    '',
  ].join('\n');
}
