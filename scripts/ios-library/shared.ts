import { resolve } from 'node:path';
import { parseHowToDraft, type HowToDraft } from '../../src/domain/howto';
import { historyFor, searchHistories } from '../../src/domain/history';
import {
  BUILT_IN,
  findInLibrary,
  isValidLibraryName,
  libraryKey,
  mergeLibrary,
  parseSharedEntry,
  pickMains,
  pickMuscles,
  mainMuscles,
  searchLibrary,
  similarTo,
  tidyName,
  type Muscle,
  type MusclePick,
  type SharedEntry,
} from '../../src/domain/library';
import { canReport, reportUrl } from '../../src/domain/report';
import { buildHistories, muscleWeek, weekStart, type StatsInput } from '../../src/domain/stats';
import type { Metric } from '../../src/domain/types';

/*
 * The shared library's cases for the iPhone: what the web makes of rows from the server, how they
 * mix with the built-in exercises, and the names done before. All made up.
 */

export const SHARED_PATH = resolve(import.meta.dirname, '../../ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/shared-library.json');

const row = (name: string, more: object = {}) => ({
  id: `id-${name}`, name, metric: 'weight_reps', muscles: ['obliques', 'abs'], equipment: ['barbell'], status: 'approved', mine: false, mains: 1, howto: null, ...more,
});
const howto = { setup: ['Wedge the bar in a corner.'], steps: ['Turn to one hip.', 'Come back over your head.'], cues: ['long arms'], mistakes: ['Rounding your back.'] };
const long = (n: number) => 'x'.repeat(n);

const uuid = '00000000-0000-4000-8000-0000000000aa';
/** Which shared exercises offer a report, and what the email says. */
const REPORTED = [
  row('Synthetic corner twist', { id: uuid }), row("Dog's (left/right) & 1.5, +5-up", { id: uuid }), row('Приседания 2', { id: uuid }),
  row('odd id', { id: 'x&cc=a@example.invalid' }), row('yours', { id: uuid, mine: true }), row('waiting', { id: uuid, mine: true, status: 'pending' }),
];

/** What a server could send, good and bad. */
const ROWS: unknown[] = [
  row('Synthetic corner twist', { howto }),
  row('  Synthetic \t sled   row ', { muscles: ['upper back', 'lats', 'biceps'], mains: 2, equipment: ['other'] }),
  row('Zercher marche élan', { status: 'pending', mine: true, muscles: [], equipment: [] }),
  row('ab', { metric: 'time' }), row('Приседания 2', { metric: 'reps_only' }), row("Dog's (left/right) & 1.5, +5-up"),
  // Names
  row('a'), row(''), row(long(60)), row(long(61)), row('two\nlines'), row('emoji 😀'), row('<b>bold</b>'), row('semi;colon'), row('under_score'),
  row('comb e\u0301'), row('zero\u200bwidth'), row('𝐁old'), row('x', { name: 7 }), row('x', { name: null }),
  // Kinds and limits
  row('bad metric', { metric: 'interval' }), row('bad status', { status: 'rejected' }), row('no status', { status: undefined }),
  row('long id', { id: long(100) }), row('longer id', { id: long(101) }), row('number id', { id: 4 }),
  row('new muscle', { muscles: ['neck', 'traps', 'chest'], mains: 2 }), row('only new muscles', { muscles: ['neck'] }),
  row('all new mains', { muscles: ['neck', 'chest'], mains: 1 }), row('muscle type', { muscles: ['chest', 3, null] }),
  row('six muscles', { muscles: ['chest', 'biceps', 'triceps', 'forearms', 'traps', 'lats'], mains: 9 }),
  row('seven muscles', { muscles: ['chest', 'biceps', 'triceps', 'forearms', 'traps', 'lats', 'abs'] }),
  row('new gear', { equipment: ['barbell', 'jetpack'] }), row('five pieces', { equipment: ['barbell', 'cable', 'band', 'bench', 'other'] }),
  row('muscles text', { muscles: 'chest' }), row('no gear', { equipment: undefined }),
  row('mains zero', { mains: 0 }), row('mains minus', { mains: -1 }), row('mains half', { mains: 1.5 }), row('mains text', { mains: '2' }), row('mains gone', { mains: undefined }),
  row('mine text', { mine: 'true' }), row('extra field', { secret: 'x', aliases: ['rdl'], stretch: true }),
  // How-tos: a bad one is dropped and the exercise kept
  row('trimmed how-to', { howto: { steps: ['  Go.  '] } }), row('empty how-to', { howto: { setup: [], steps: [] } }), row('null section', { howto: { steps: ['Go.'], cues: null } }),
  row('list how-to', { howto: ['Go.'] }), row('blank line', { howto: { steps: ['  '] } }), row('line of 120', { howto: { steps: [long(120)] } }), row('line of 121', { howto: { steps: [long(121)] } }),
  row('six steps', { howto: { steps: ['1', '2', '3', '4', '5', '6'] } }), row('tab in line', { howto: { cues: ['a\tb'] } }), row('link', { howto: { cues: ['see HTTPS://example.invalid'] } }),
  row('www', { howto: { cues: ['see WWW.example.invalid'] } }), row('awww', { howto: { cues: ['awww. cute'] } }), row('dash www', { howto: { cues: ['a-www.x'] } }),
  row('exactly 1200', { howto: { setup: [long(120), long(120), long(120)], steps: [long(120), long(120), long(120), long(120), long(120)], cues: [long(120), long(120)] } }),
  row('over 1200', { howto: { setup: [long(120), long(120), long(120)], steps: [long(120), long(120), long(120), long(120), long(120)], cues: [long(120), long(120), 'x'] } }),
  row('number line', { howto: { cues: [1] } }),
  null, 'text', 5, [], {},
];

/** A list that overlaps the built-ins, itself, and other spellings. */
const LIST: unknown[] = [
  ROWS[0], ROWS[1], ROWS[2],
  row('Bench  PRESS'), row('RDL', { muscles: ['chest'] }), row('Seated calf raise', { muscles: ['calves'], equipment: ['machine'] }),
  row('synthetic pull', { status: 'pending', mine: true, muscles: ['biceps'], id: 'waiting' }), row('Synthetic Pull', { muscles: ['lats', 'biceps'], mains: 2, id: 'approved' }),
  row('synthetic press', { muscles: ['chest', 'triceps'] }), row('Synthetic press up', { metric: 'reps_only', muscles: ['chest'], equipment: ['bodyweight'] }),
  row('synthetic-press', { muscles: ['chest'], equipment: ['bench', 'barbell'] }), row('Élan press', { muscles: ['chest'] }), row('elan press', { muscles: ['chest'] }), row('Zebra press', { muscles: ['chest'], mains: 0 }),
  row('Synthetic shrug', { muscles: ['shoulders', 'traps'], mains: 2 }), row('Synthetic sprint', { metric: 'time', muscles: ['cardio', 'calves'], equipment: ['other'] }), row('Synthetic mystery', { muscles: [] }),
];

const TYPED = ['synthetic', 'Synthetic press', 'synthetic-press', 'press', 'elan', 'élan', 'zebra', 'row', 'sled', 'twist', 'syn pull', 'pull', 'synthetic pull', 'rdl', 'bench press', 'calf', 'seated calf raise', 'marche', 'zzz', ''];

const DAY = 86_400_000;
const NOW = Date.UTC(2026, 0, 13, 12);
const drafts: Partial<HowToDraft>[] = [
  {}, { steps: '\n  \n' }, { setup: ' Stand tall \r\n\r\nGrip wide', cues: 'slow' }, { setup: 'a\nb\nc\nd' }, { steps: '1\n2\n3\n4\n5\n6' }, { cues: '1\n2\n3\n4\n5' }, { mistakes: '1\n2\n3\n4' },
  { steps: long(121) }, { steps: 'a\tb' }, { cues: 'www.example.invalid' }, { cues: 'http://example.invalid' }, { setup: 'a\nb\nc\nd', steps: long(121) },
  { setup: [long(120), long(120), long(120)].join('\n'), steps: [long(120), long(120), long(120), long(120), long(120)].join('\n'), cues: [long(120), long(120), 'x'].join('\n') },
];

/** Training under made-up names, some logged several ways or under a built-in alias. */
function past(): StatsInput {
  const exercises: object[] = [];
  const logs: object[] = [];
  const add = (name: string, metric: Metric, daysAgo: number) => {
    const id = `e${exercises.length}`;
    exercises.push({ id, programId: 'p', name, metric, repRange: '8-12', progression: { type: 'none', unit: 'kg', increment: 0 }, updatedAt: 1 });
    const date = NOW - daysAgo * DAY - exercises.length * 1000; // never two at once
    logs.push({ id: `l${id}`, setPlanId: `s${id}`, exerciseId: id, programId: 'p', week: 1, done: true, date, updatedAt: date, ...(metric === 'time' ? { actualTime: 30 } : { actualReps: 8, ...(metric === 'weight_reps' ? { actualWeight: 40 } : {}) }) });
  };
  add('Synthetic corner twist', 'weight_reps', 0);
  add('Synthetic Pull', 'weight_reps', 1);
  add('Synthetic hold', 'time', 0);
  add('Synthetic steps', 'reps_only', 2);
  add('Squat', 'weight_reps', 9);
  add('My own press', 'weight_reps', 0);
  add('Synthetic mystery', 'weight_reps', 0);
  add('Synthetic shrug', 'weight_reps', 0);
  add('Synthetic sprint', 'time', 0);
  return { programs: [{ id: 'p', name: 'Plan', isTemplate: false }], exercises, logs, workouts: [], days: [] } as unknown as StatsInput;
}

export function sharedCases() {
  const parsed = (raw: unknown) => {
    const e = parseSharedEntry(JSON.parse(JSON.stringify(raw)));
    return e ? { ...e, mains: e.mains ?? 1 } : null;
  };
  const shared = LIST.map(parseSharedEntry).filter((x): x is SharedEntry => x !== undefined);
  const library = mergeLibrary(shared);
  const names = (xs: { name: string }[]) => xs.map((x) => x.name);
  const metrics: Metric[] = ['weight_reps', 'reps_only', 'time'];
  const input = past();
  const histories = buildHistories(input);
  const suggest = (typed: string) => {
    const match = findInLibrary(typed, library);
    const exact = match && libraryKey(match.name) === libraryKey(typed);
    return exact ? [] : searchLibrary(typed, library, 5);
  };

  const toggles: { main: boolean; muscle: Muscle }[] = [
    { main: false, muscle: 'chest' }, { main: false, muscle: 'triceps' }, { main: true, muscle: 'triceps' }, { main: false, muscle: 'abs' }, { main: true, muscle: 'chest' },
    { main: true, muscle: 'triceps' }, { main: false, muscle: 'triceps' }, { main: false, muscle: 'biceps' }, { main: true, muscle: 'biceps' }, { main: false, muscle: 'abs' }, { main: false, muscle: 'biceps' }, { main: false, muscle: 'chest' },
  ];
  let pick: MusclePick = { muscles: [], mains: 1 };
  const picks = toggles.map(({ main, muscle }) => {
    const flip = (xs: Muscle[]) => (xs.includes(muscle) ? xs.filter((x) => x !== muscle) : [...xs, muscle]);
    pick = main ? pickMains(pick, flip(mainMuscles(pick))) : pickMuscles(pick, flip(pick.muscles));
    return { main, muscle, muscles: pick.muscles, mains: pick.mains ?? 1 };
  });

  return {
    format: 'workout-guy/ios-shared-library-cases@1',
    parse: ROWS.map((raw) => ({ raw: raw === undefined ? null : raw, entry: parsed(raw) })),
    names: [' ok  name ', 'a', long(60), long(61), 'naïve', '日本', 'x_y', 'tab\tname', 'a😀b', '½ rep', 'Ⅳ row'].map((n) => [n, tidyName(n), isValidLibraryName(n)]),
    drafts: drafts.map((d) => {
      const draft = { setup: '', steps: '', cues: '', mistakes: '', ...d };
      const { howto, error, total } = parseHowToDraft(draft);
      return { draft, howto: howto ?? null, error: error ?? null, total };
    }),
    picks,
    // The email link on an exercise someone else suggested, and the one without an exercise.
    reports: [null, ...REPORTED].map((raw) => {
      const e = raw ? parseSharedEntry(raw) : undefined;
      return { raw, url: raw === null ? reportUrl() : canReport(e) ? reportUrl(e) : null };
    }),
    list: LIST,
    merged: library.slice(BUILT_IN.length).map((e) => ({ name: e.name, id: (e as SharedEntry).id })),
    find: TYPED.map((t) => [t, findInLibrary(t, library)?.name ?? null]),
    search: TYPED.flatMap((query) => [undefined, ...metrics].map((metric) => ({
      query, ...(metric ? { metric } : {}), limit: 12, names: names(searchLibrary(query, metric ? library.filter((e) => e.metric === metric) : library, 12)),
    }))),
    swaps: [...names(shared), 'bench press', 'lat pulldown', 'shrug', 'overhead press', 'jump rope'].map((name) => ({ name, limit: 40, names: names(similarTo(name, library, 40)) })),
    training: { programs: input.programs, exercises: input.exercises, logs: input.logs, date: NOW },
    muscles: muscleWeek(input, (n) => findInLibrary(n, library), weekStart(NOW)),
    // What the new-exercise form offers (ExerciseForm `done`, NameField `doneNow` and `suggestions`).
    done: ['synthetic', 'Synthetic pull', 'press', 'back', 'squat', 'my own press', 'own  PRESS', 'steps', 'zzz', 'plan', ' '].flatMap((typed) => metrics.map((metric) => {
      const known = historyFor(histories, typed, metric);
      const done = typed.trim() && !known ? searchHistories(histories.values(), typed, 3).filter((h) => libraryKey(h.name) !== libraryKey(typed)) : [];
      const keys = new Set(done.map((h) => libraryKey(h.name)));
      return { typed, metric, known: known?.name ?? null, done: done.map((h) => [h.name, h.metric]), suggestions: names(suggest(typed)).filter((n) => !keys.has(libraryKey(n))) };
    })),
  };
}

/** One case per line. */
export function sharedText(): string {
  const lines = Object.entries(sharedCases()).map(([key, value]) =>
    `  ${JSON.stringify(key)}: ${Array.isArray(value) ? `[\n${value.map((x) => `    ${JSON.stringify(x)}`).join(',\n')}\n  ]` : JSON.stringify(value)}`);
  return `{\n${lines.join(',\n')}\n}\n`;
}
