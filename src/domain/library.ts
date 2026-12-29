import { importedEntries } from './catalog';
import { parseHowTo, type HowTo } from './howto';
import type { Exercise, LibraryMetric, Metric } from './types';

/*
 * The exercise library: a catalog of common exercises built into the app, plus the shared
 * library people add to (see supabase/schema.sql, library_*). An exercise in a program is
 * still free text; the library only suggests names, how they're logged, and what they work.
 *
 * The muscle and equipment lists are fixed: the server only accepts these values (keep the
 * two in sync; a test checks).
 */

export const MUSCLES = [
  'chest',
  'shoulders',
  'front delts',
  'side delts',
  'rear delts',
  'biceps',
  'triceps',
  'forearms',
  'traps',
  'upper back',
  'lats',
  'lower back',
  'abs',
  'obliques',
  'glutes',
  'quads',
  'hamstrings',
  'adductors',
  'abductors',
  'calves',
  'cardio',
] as const;
export type Muscle = (typeof MUSCLES)[number];

/** The muscle groups sets count for, and the body map draws: not cardio, and not `shoulders`, which is all three delts. */
export type MuscleGroup = Exclude<Muscle, 'cardio' | 'shoulders'>;

/**
 * The muscle groups a tag stands for. `shoulders` is for an exercise that doesn't say which part of
 * the shoulder it works (from an older app or a vague list), so it counts for all of it.
 */
export const groupsOf = (m: Muscle): MuscleGroup[] => (m === 'cardio' ? [] : m === 'shoulders' ? ['front delts', 'side delts', 'rear delts'] : [m]);

export const EQUIPMENT = ['barbell', 'dumbbell', 'kettlebell', 'cable', 'machine', 'bodyweight', 'band', 'bench', 'pull-up bar', 'cardio machine', 'other'] as const;
export type Equipment = (typeof EQUIPMENT)[number];

export const LIBRARY_LIMITS = { name: 60, muscles: 6, equipment: 4 } as const;

/** How hard a jump, hop, bound or throw lands. */
export const INTENSITIES = ['low', 'medium', 'high'] as const;
export type Intensity = (typeof INTENSITIES)[number];

export interface LibraryEntry {
  name: string;
  /** Other names for the same exercise: history under any of them is one line on a chart. */
  aliases?: string[];
  /** Search hints for variations that are logged apart ("seated calf raise" finds "calf raise"). */
  related?: string[];
  metric: LibraryMetric;
  /** The muscles it works, main ones first. */
  muscles: Muscle[];
  /** How many of `muscles` are main ones, counted from the front. 1 when left out. */
  mains?: number;
  equipment: Equipment[];
  /** A stretch or mobility move: logged as usual, but doesn't count toward muscles on the body map. */
  stretch?: boolean;
  /**
   * A jump, hop, bound or throw, and how hard it is. Only the built-in catalog has this, and it's
   * never synced. It's swapped only for others like it, starts with fewer reps and more rest, counts
   * as half a set on the body map, and more reps isn't a record.
   */
  plyometric?: Intensity;
}

/** An exercise's muscles, and how many of them are main ones. */
export type MusclePick = Pick<LibraryEntry, 'muscles' | 'mains'>;

export const mainMuscles = ({ muscles, mains = 1 }: MusclePick): Muscle[] => muscles.slice(0, mains);

/** The muscles changed to `next` (one added at the end or taken out). The main ones that are left stay main. */
export function pickMuscles(from: MusclePick, next: Muscle[]): MusclePick {
  const main = mainMuscles(from).filter((m) => next.includes(m));
  return { muscles: [...main, ...next.filter((m) => !main.includes(m))], mains: main.length || 1 };
}

/** The main muscles changed to `main`, which are put first. There's always at least one. */
export function pickMains(from: MusclePick, main: Muscle[]): MusclePick {
  if (main.length === 0) return from;
  return { muscles: [...main, ...from.muscles.filter((m) => !main.includes(m))], mains: main.length };
}

/** From the shared library: approved, or added by this account and still waiting for review. */
export interface SharedEntry extends LibraryEntry {
  id: string;
  status: 'approved' | 'pending';
  mine: boolean;
  howto?: HowTo;
}

/** Same exercise, whatever the capitalization or spacing (matches the server's library_key). */
export const libraryKey = (name: string): string => name.trim().toLowerCase().replace(/\s+/g, ' ');

/** Tidy a typed name the way the server stores it. */
export const tidyName = (name: string): string => name.trim().replace(/\s+/g, ' ');

// Letters (any language), digits, spaces and a little punctuation. Mirrors the server's check.
const NAME_OK = /^[\p{L}\p{N} '()/&.,+-]+$/u;

export function isValidLibraryName(name: string): boolean {
  const n = tidyName(name);
  return n.length >= 2 && n.length <= LIBRARY_LIMITS.name && NAME_OK.test(n);
}

const W = 'weight_reps' as const;
const R = 'reps_only' as const;
const T = 'time' as const;

const e = (name: string, metric: LibraryMetric, main: Muscle[], others: Muscle[], equipment: Equipment[], aliases?: string[], related?: string[]): LibraryEntry => ({
  name,
  metric,
  muscles: [...main, ...others],
  ...(main.length === 1 ? {} : { mains: main.length }),
  equipment,
  aliases,
  related,
});

/** Hand-written: the exercises the templates use and the most common lifts, with aliases. Main muscles, then the others. */
export const CURATED: LibraryEntry[] = [
  // legs
  e('back squat', W, ['quads', 'glutes'], ['adductors', 'lower back'], ['barbell'], ['squat', 'barbell squat', 'barbell back squat']),
  e('front squat', W, ['quads', 'glutes'], ['abs'], ['barbell']),
  e('dumbbell back squat', W, ['quads', 'glutes'], ['adductors'], ['dumbbell'], ['dumbbell squat']),
  e('goblet squat', W, ['quads', 'glutes'], ['adductors'], ['dumbbell', 'kettlebell'], ['kettlebell squat']),
  e('bulgarian split squat', W, ['quads', 'glutes'], [], ['dumbbell', 'bench'], ['rear foot elevated split squat'], ['split squat']),
  e('walking lunge', W, ['quads', 'glutes'], ['hamstrings'], ['dumbbell'], undefined, ['lunge', 'lunges']),
  e('step-up', W, ['quads', 'glutes'], [], ['dumbbell', 'bench'], ['step up']),
  e('leg press', W, ['quads', 'glutes'], [], ['machine']),
  e('leg extension', W, ['quads'], [], ['machine']),
  e('leg curl', W, ['hamstrings'], [], ['machine'], ['hamstring curl'], ['lying leg curl', 'seated leg curl']),
  e('deadlift', W, ['hamstrings', 'glutes', 'lower back'], ['traps', 'quads'], ['barbell'], ['conventional deadlift']),
  e('romanian deadlift', W, ['hamstrings', 'glutes'], ['lower back'], ['barbell', 'dumbbell'], ['rdl'], ['stiff leg deadlift']),
  e('hip thrust', W, ['glutes'], ['hamstrings'], ['barbell', 'bench'], ['barbell hip thrust']),
  e('glute bridge', W, ['glutes'], ['hamstrings'], ['bodyweight', 'barbell']),
  e('glute hyperextension', R, ['glutes'], ['hamstrings', 'lower back'], ['bench'], undefined, ['back extension', 'hyperextension']),
  e('kettlebell swing', W, ['glutes', 'hamstrings'], ['lower back'], ['kettlebell']),
  e('abduction machine', W, ['abductors'], ['glutes'], ['machine'], ['hip abduction']),
  e('adduction machine', W, ['adductors'], [], ['machine'], ['hip adduction']),
  e('calf raise', W, ['calves'], [], ['machine', 'dumbbell'], undefined, ['standing calf raise', 'seated calf raise']),
  // push
  e('bench press', W, ['chest'], ['triceps', 'front delts'], ['barbell', 'bench'], ['barbell bench press', 'flat bench']),
  e('dumbbell bench press', W, ['chest'], ['triceps', 'front delts'], ['dumbbell', 'bench'], undefined, ['dumbbell press']),
  e('incline dumbbell press', W, ['chest'], ['front delts', 'triceps'], ['dumbbell', 'bench'], undefined, ['incline press', 'incline bench press']),
  e('chest fly', W, ['chest'], [], ['cable', 'dumbbell', 'machine'], ['pec fly'], ['cable fly', 'pec deck']),
  e('push-up', R, ['chest'], ['triceps', 'front delts'], ['bodyweight'], ['push up', 'pushup', 'pushups']),
  e('dip', R, ['chest', 'triceps'], ['front delts'], ['bodyweight'], ['dips', 'chest dips'], ['tricep dip']),
  e('overhead press', W, ['front delts', 'side delts'], ['triceps', 'traps'], ['barbell', 'dumbbell'], ['ohp', 'military press'], ['shoulder press']),
  e('dumbbell shoulder press', W, ['front delts', 'side delts'], ['triceps', 'traps'], ['dumbbell'], ['seated dumbbell press', 'seated dumbbell shoulder press']),
  e('lateral raise', W, ['side delts'], ['front delts', 'traps'], ['dumbbell', 'cable'], ['side raise', 'lateral raises']),
  e('tricep pushdown', W, ['triceps'], [], ['cable'], ['triceps pushdown', 'cable pushdown', 'v-bar tricep pushdown']),
  e('overhead tricep extension', W, ['triceps'], [], ['dumbbell', 'cable'], ['dumbbell tricep extension', 'seated dumbbell tricep extension']),
  e('skull crusher', W, ['triceps'], [], ['barbell', 'dumbbell', 'bench'], ['lying tricep extension', 'ez-bar lying triceps extension']),
  // pull
  e('pull-up', R, ['lats'], ['upper back', 'biceps'], ['pull-up bar'], ['pull up', 'pullup', 'pull-ups']),
  e('chin-up', R, ['lats', 'biceps'], ['upper back'], ['pull-up bar'], ['chin up', 'chinup']),
  e('pull-up negatives', W, ['lats'], ['upper back', 'biceps'], ['pull-up bar'], ['negative pull-up']),
  e('lat pulldown', W, ['lats'], ['upper back', 'biceps'], ['cable', 'machine'], ['pulldown']),
  e('barbell row', W, ['upper back', 'lats'], ['biceps', 'rear delts', 'lower back'], ['barbell'], ['bent over row', 'bent-over row', 'bent-over barbell row']),
  e('dumbbell row', W, ['upper back', 'lats'], ['biceps', 'rear delts'], ['dumbbell', 'bench'], ['one arm row', 'single arm row', 'single-arm dumbbell row']),
  e('seated cable row', W, ['upper back', 'lats'], ['biceps', 'rear delts'], ['cable'], ['cable row']),
  e('face pull', W, ['rear delts', 'upper back'], ['traps'], ['cable', 'band']),
  e('rear delt fly', W, ['rear delts', 'upper back'], ['traps'], ['dumbbell', 'cable', 'machine'], ['reverse fly']),
  e('bicep curl', W, ['biceps'], ['forearms'], ['dumbbell', 'barbell', 'cable'], ['biceps curl', 'dumbbell curl'], ['curl']),
  e('hammer curl', W, ['biceps'], ['forearms'], ['dumbbell']),
  // core
  e('plank', T, ['abs'], ['obliques'], ['bodyweight'], ['front plank']),
  e('side plank', T, ['obliques'], ['abs'], ['bodyweight']),
  e('hollow body hold', T, ['abs'], [], ['bodyweight'], ['hollow hold']),
  e('dead bug', R, ['abs'], [], ['bodyweight']),
  e('hanging leg raise', R, ['abs'], [], ['pull-up bar'], undefined, ['leg raise', 'hanging knee raise']),
  e('cable crunch', W, ['abs'], [], ['cable']),
  e('crunches', T, ['abs'], [], ['bodyweight'], ['crunch'], ['sit-up', 'sit up']),
  e('russian twists', T, ['obliques', 'abs'], [], ['bodyweight'], ['russian twist']),
  e('mountain climbers', T, ['abs'], ['cardio', 'front delts'], ['bodyweight'], ['mountain climber']),
  e('high-plank shoulder taps', T, ['abs'], ['front delts'], ['bodyweight'], ['shoulder taps']),
  // conditioning
  e('bodyweight squats', T, ['quads', 'glutes'], [], ['bodyweight'], ['air squat', 'air squats', 'bodyweight squat']),
  { ...e('jump squats', T, ['quads', 'glutes'], ['cardio'], ['bodyweight'], ['jump squat', 'squat jump', 'squat jumps']), plyometric: 'low' },
  e('dumbbell thrusters', T, ['quads', 'front delts'], ['cardio'], ['dumbbell'], ['thruster', 'thrusters']),
  e('burpees', T, ['cardio'], ['chest', 'quads'], ['bodyweight'], ['burpee']),
  e('jumping jacks', T, ['cardio'], [], ['bodyweight']),
  e('high knees', T, ['cardio'], [], ['bodyweight']),
  e('jump rope', T, ['cardio'], ['calves'], ['other'], ['skipping', 'skipping rope']),
  e('treadmill', T, ['cardio'], ['calves', 'quads', 'glutes', 'hamstrings'], ['cardio machine'], ['run', 'running', 'treadmill run', 'treadmill running']),
  e('stationary bike', T, ['cardio'], [], ['cardio machine'], ['bike', 'cycling', 'exercise bike']),
  e('rowing machine', T, ['cardio'], ['upper back'], ['cardio machine'], ['rower', 'erg']),
  e('stair climber', T, ['cardio'], ['glutes'], ['cardio machine'], ['stairmaster']),
  e('elliptical', T, ['cardio'], ['glutes', 'quads', 'calves', 'hamstrings', 'lats'], ['cardio machine'], ['elliptical trainer']),
];

/** Built into the app: the hand-written entries, then the imported lists (see catalog.ts). Names and aliases are unique by libraryKey. */
export const BUILT_IN: LibraryEntry[] = [...CURATED, ...importedEntries(CURATED)];

// The hand-written entries are the common ones: they win ties in search and swaps.
const COMMON = new Set<LibraryEntry>(CURATED);
const common = (x: LibraryEntry): number => (COMMON.has(x) ? 0 : 1);

/** A sensible starting rep or time range for a metric. */
export const defaultRange = (metric: Metric): string => (metric === 'interval' ? '1' : metric === 'time' ? '30s-45s' : metric === 'reps_only' ? '8-15' : '8-12');

const PLYO_START = {
  low: { repRange: '10-15', restSeconds: 60 },
  medium: { repRange: '4-6', restSeconds: 120 },
  high: { repRange: '2-3', restSeconds: 180 },
} as const satisfies Record<Intensity, { repRange: string; restSeconds: number }>;

/** What a new exercise starts with. A jump gets few reps, a long rest and no added weight; a timed one keeps the usual time range. */
export function startFor(metric: Metric, plyometric?: Intensity): { repRange: string; restSeconds: number; progression: Exercise['progression']['type'] } {
  if (!plyometric || metric === 'interval') return { repRange: defaultRange(metric), restSeconds: 90, progression: 'double_progression' };
  const start = PLYO_START[plyometric];
  return { repRange: metric === 'time' ? defaultRange(metric) : start.repRange, restSeconds: start.restSeconds, progression: 'none' };
}

/**
 * A new exercise given another name or metric. Its range, rest and progression follow (see
 * `startFor`), except where they were already changed by hand. A new metric always gets a new range.
 */
export function restart<T extends Pick<Exercise, 'name' | 'metric' | 'repRange' | 'restSeconds' | 'progression'>>(cur: T, to: { name?: string; metric?: Metric }, entries: LibraryEntry[]): T {
  const { name = cur.name, metric = cur.metric } = to;
  const was = startFor(cur.metric, findInLibrary(cur.name, entries)?.plyometric);
  const now = startFor(metric, findInLibrary(name, entries)?.plyometric);
  return {
    ...cur,
    name,
    metric,
    repRange: metric !== cur.metric || cur.repRange === was.repRange ? now.repRange : cur.repRange,
    restSeconds: cur.restSeconds === was.restSeconds ? now.restSeconds : cur.restSeconds,
    progression: cur.progression.type === was.progression ? { ...cur.progression, type: now.progression } : cur.progression,
  };
}

/**
 * Built-ins and shared entries in one list, one per name. A built-in wins over a shared entry with
 * the same name or alias; an approved shared entry wins over a pending one.
 */
export function mergeLibrary(shared: SharedEntry[]): (LibraryEntry | SharedEntry)[] {
  const taken = new Set<string>();
  for (const b of BUILT_IN) for (const n of [b.name, ...(b.aliases ?? [])]) taken.add(libraryKey(n));
  const out: (LibraryEntry | SharedEntry)[] = [...BUILT_IN];
  for (const s of [...shared].sort((a, b) => (a.status === b.status ? 0 : a.status === 'approved' ? -1 : 1))) {
    const k = libraryKey(s.name);
    if (taken.has(k)) continue;
    taken.add(k);
    out.push(s);
  }
  return out;
}

let aliasIndex: Map<string, LibraryEntry> | undefined;

/**
 * The key an exercise's progress history is filed under. A built-in name or one of its aliases
 * ("squat", "barbell back squat") files under the built-in name ("back squat"), as long as it's
 * logged the same way; anything else under its own name. Related names don't count: a seated
 * calf raise isn't a calf raise for records.
 */
export function historyKey(name: string, metric: Metric): string {
  aliasIndex ??= new Map(BUILT_IN.flatMap((x) => [x.name, ...(x.aliases ?? [])].map((n) => [libraryKey(n), x] as const)));
  const k = libraryKey(name);
  const x = aliasIndex.get(k);
  return x && x.metric === metric ? libraryKey(x.name) : k;
}

/** The entry with this exact name or alias, if any. */
export function findInLibrary(name: string, entries: (LibraryEntry | SharedEntry)[]): LibraryEntry | SharedEntry | undefined {
  const k = libraryKey(name);
  if (!k) return undefined;
  return entries.find((x) => libraryKey(x.name) === k) ?? entries.find((x) => x.aliases?.some((a) => libraryKey(a) === k));
}

/**
 * Entries matching what's typed, best first: exact name or alias, then whole words ("row" →
 * "barbell row"), then names starting with it, then a word starting with it, then anywhere. Each typed word must appear.
 */
export function searchLibrary<E extends LibraryEntry>(query: string, entries: E[], limit = 6): E[] {
  const q = libraryKey(query);
  if (!q) return [];
  const words = q.split(' ');
  const scored: [number, E][] = [];
  for (const x of entries) {
    let best = Infinity;
    for (const n of [x.name, ...(x.aliases ?? []), ...(x.related ?? [])].map(libraryKey)) {
      if (!words.every((w) => n.includes(w))) continue;
      const s =
        n === q ? 0 : ` ${n.replace(/-/g, ' ')} `.includes(` ${q.replace(/-/g, ' ')} `) ? 1 : n.startsWith(q) ? 2 : n.split(/[ -]/).some((p) => p.startsWith(words[0]!)) ? 3 : 4;
      // An alias or related match ranks just behind the same kind of name match.
      best = Math.min(best, s * 2 + (n === libraryKey(x.name) ? 0 : 1));
    }
    if (best < Infinity) scored.push([best, x]);
  }
  return scored
    .sort((a, b) => a[0] - b[0] || common(a[1]) - common(b[1]) || a[1].name.length - b[1].name.length || a[1].name.localeCompare(b[1].name))
    .slice(0, limit)
    .map(([, x]) => x);
}

const isArr = (v: unknown): v is unknown[] => Array.isArray(v);

/** A shared entry from the server, checked before it's kept. */
export function parseSharedEntry(raw: unknown): SharedEntry | undefined {
  if (typeof raw !== 'object' || raw === null) return undefined;
  const r = raw as Record<string, unknown>;
  const { id, name, metric, muscles, equipment, status, mine } = r;
  if (typeof id !== 'string' || id.length > 100 || typeof name !== 'string' || !isValidLibraryName(name)) return undefined;
  if (metric !== 'weight_reps' && metric !== 'reps_only' && metric !== 'time') return undefined;
  if (status !== 'approved' && status !== 'pending') return undefined;
  if (!isArr(muscles) || !isArr(equipment) || muscles.length > LIBRARY_LIMITS.muscles || equipment.length > LIBRARY_LIMITS.equipment) return undefined;
  if (!equipment.every((q) => (EQUIPMENT as readonly unknown[]).includes(q))) return undefined;
  // A muscle this version doesn't know was added by a newer one: keep the entry without it.
  const known = (m: unknown): m is Muscle => (MUSCLES as readonly unknown[]).includes(m);
  const given = typeof r['mains'] === 'number' && Number.isInteger(r['mains']) && r['mains'] >= 0 ? r['mains'] : 1;
  const mains = muscles.length === 0 ? 1 : muscles.slice(0, given).filter(known).length;
  const howto = parseHowTo(r['howto']);
  return {
    id,
    name: tidyName(name),
    metric,
    muscles: muscles.filter(known),
    ...(mains === 1 ? {} : { mains }),
    equipment: equipment as Equipment[],
    status,
    mine: mine === true,
    ...(howto ? { howto } : {}),
  };
}

/** A suggestion waiting for review, as a library admin sees it. Its name may still need fixing, so it's any text. */
export interface Suggestion extends Omit<LibraryEntry, 'aliases' | 'related'> {
  id: string;
  suggestedBy: number;
  howto?: HowTo;
}

export function parseSuggestion(raw: unknown): Suggestion | undefined {
  const r = raw as Record<string, unknown> | null;
  const e = parseSharedEntry({ ...r, status: 'pending', name: 'placeholder' });
  if (!e || typeof r?.['name'] !== 'string') return undefined;
  // Tagged with a muscle only a newer version knows: approving it here would lose that, so it waits for an update.
  if ((r['muscles'] as unknown[]).length !== e.muscles.length) return undefined;
  const { id, metric, muscles, mains, equipment, howto } = e;
  return {
    id,
    name: r['name'].slice(0, 200),
    metric,
    muscles,
    ...(mains === undefined ? {} : { mains }),
    equipment,
    ...(howto ? { howto } : {}),
    suggestedBy: Number(r['suggested_by']) || 1,
  };
}

/**
 * Exercises that could stand in for `name`: logged the same way, working one of its main muscles, jumps only for jumps,
 * ranked by how many main muscles they have in common, then how many muscles and pieces of equipment they share; common exercises first among equals.
 */
export function similarTo<E extends LibraryEntry>(name: string, entries: E[], limit = 5): E[] {
  const self = findInLibrary(name, entries);
  if (!self || self.muscles.length === 0) return [];
  // By muscle group, so "shoulders" and "side delts" match. Cardio has no group: it's itself.
  const parts = (ms: Muscle[]): Muscle[] => [...new Set(ms.flatMap((m): Muscle[] => (m === 'cardio' ? [m] : groupsOf(m))))];
  const main = parts(mainMuscles(self));
  const all = parts(self.muscles);
  return entries
    .filter((x) => x !== self && x.metric === self.metric && !x.plyometric === !self.plyometric && parts(x.muscles).some((m) => main.includes(m)))
    .map((x): [number, number, E] => {
      const theirs = parts(mainMuscles(x));
      return [
        theirs.filter((m) => main.includes(m)).length / Math.max(theirs.length, main.length),
        (COMMON.has(x) ? 2 : 0) +
          parts(x.muscles).filter((m) => all.includes(m)).length * 2 +
          x.equipment.filter((q) => self.equipment.includes(q)).length,
        x,
      ];
    })
    .sort((a, b) => b[0] - a[0] || b[1] - a[1] || a[2].name.localeCompare(b[2].name))
    .slice(0, limit)
    .map(([, , x]) => x);
}
