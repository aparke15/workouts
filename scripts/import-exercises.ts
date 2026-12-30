/*
 * Converts exercise lists (CSV) into the app's exercise format, one JSON file per CSV:
 *
 *   pnpm import-exercises local-assets/some-list.csv [more.csv ...]
 *
 * writes src/data/exercises/some-list.json. Add the new file to SOURCES in
 * src/domain/catalog.ts to put it in the app; duplicates across files and of the hand-written
 * entries in library.ts are dropped there, so each file can be converted on its own.
 *
 * Columns are recognized by name (see COLUMNS): an exercise name, muscles (main ones first,
 * then secondary), body part, equipment, category. Only names, muscles, equipment and how the
 * exercise is logged are kept, and a plyometric's intensity: never descriptions, instructions, images or anything else.
 * Muscle and equipment words are mapped onto the app's fixed lists (see MUSCLE_WORDS and
 * EQUIPMENT_WORDS); words it doesn't know are listed at the end so you can add them.
 *
 * Runs on Node's built-in TypeScript support: no dependencies, so it keeps its own copy of the
 * muscle and equipment lists (a test checks they match library.ts).
 */
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';

export const FORMAT = 'workout-guy/exercises@1';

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
];
export const EQUIPMENT = ['barbell', 'dumbbell', 'kettlebell', 'cable', 'machine', 'bodyweight', 'band', 'bench', 'pull-up bar', 'cardio machine', 'other'];

type Metric = 'weight_reps' | 'reps_only' | 'time';

export const INTENSITIES = ['low', 'medium', 'high'] as const;
type Intensity = (typeof INTENSITIES)[number];

export interface ExerciseRow {
  name: string;
  /** Other names for the same exercise, including one it had before a rename. */
  aliases?: string[];
  metric: Metric;
  /** Main ones first. */
  muscles: string[];
  /** How many of `muscles` are main ones; left out when it's 1. */
  mains?: number;
  equipment: string[];
  /** Left out unless it's a stretch or mobility move (doesn't count toward muscles on the body map). */
  stretch?: boolean;
  /** How hard it lands, for a jump, hop, bound or throw. Left out for everything else. */
  plyometric?: Intensity;
}

export interface ExerciseFile {
  format: typeof FORMAT;
  source: string;
  exercises: ExerciseRow[];
}

// ---------- vocabulary ----------

/** Words for muscles (lowercase, underscores as spaces) → the app's muscles. An empty list means "known, but no muscle of ours". */
const MUSCLE_WORDS: Record<string, string[]> = {
  chest: ['chest'],
  pectorals: ['chest'],
  pecs: ['chest'],
  'pectoralis major': ['chest'],
  'serratus anterior': ['chest'],
  shoulders: ['shoulders'],
  'front delts': ['front delts'],
  'side delts': ['side delts'],
  'rear delts': ['rear delts'],
  shoulder: ['shoulders'],
  delts: ['shoulders'],
  deltoids: ['shoulders'],
  'anterior deltoid': ['front delts'],
  'lateral deltoid': ['side delts'],
  'posterior deltoid': ['rear delts'],
  supraspinatus: ['side delts'],
  biceps: ['biceps'],
  bicep: ['biceps'],
  'biceps brachii': ['biceps'],
  brachialis: ['biceps'],
  triceps: ['triceps'],
  tricep: ['triceps'],
  'triceps brachii': ['triceps'],
  forearms: ['forearms'],
  forearm: ['forearms'],
  'forearm flexors': ['forearms'],
  'forearm extensors': ['forearms'],
  brachioradialis: ['forearms'],
  'lower arms': ['forearms'],
  'upper back': ['upper back'],
  back: ['upper back'],
  traps: ['traps'],
  trapezius: ['traps'],
  rhomboids: ['upper back'],
  'infraspinatus teres minor': ['upper back'],
  'levator scapulae': ['traps'],
  lats: ['lats'],
  'latissimus dorsi': ['lats'],
  'lower back': ['lower back'],
  spine: ['lower back'],
  'erector spinae': ['lower back'],
  'quadratus lumborum': ['lower back'],
  abs: ['abs'],
  core: ['abs'],
  waist: ['abs'],
  'rectus abdominis': ['abs'],
  'transverse abdominis': ['abs'],
  obliques: ['obliques'],
  oblique: ['obliques'],
  glutes: ['glutes'],
  glute: ['glutes'],
  'gluteus maximus': ['glutes'],
  'gluteus medius': ['glutes'],
  quads: ['quads'],
  quadriceps: ['quads'],
  'upper legs': ['quads'],
  legs: ['quads', 'glutes'],
  hamstrings: ['hamstrings'],
  hamstring: ['hamstrings'],
  adductors: ['adductors'],
  'inner thigh': ['adductors'],
  abductors: ['abductors'],
  'outer thigh': ['abductors'],
  calves: ['calves'],
  calf: ['calves'],
  gastrocnemius: ['calves'],
  soleus: ['calves'],
  'tibialis anterior': ['calves'],
  'lower legs': ['calves'],
  cardio: ['cardio'],
  'cardiovascular system': ['cardio'],
  'full body': [],
  arms: [],
  'hip flexors': [],
  neck: [],
};

const CARDIO_MACHINES = ['treadmill', 'air bike', 'bicycle', 'elliptical', 'elliptical machine', 'rower', 'ski erg', 'stair climber', 'stationary bike', 'stepmill machine'];

/** Words for equipment → the app's equipment. Anything else ending in "machine" is a machine; other unknown words are listed. */
const EQUIPMENT_WORDS: Record<string, string[]> = {
  barbell: ['barbell'],
  bar: ['barbell'],
  'ez bar': ['barbell'],
  'trap bar': ['barbell'],
  'hex bar': ['barbell'],
  landmine: ['barbell'],
  'squat rack': ['barbell'],
  dumbbell: ['dumbbell'],
  dumbbells: ['dumbbell'],
  kettlebell: ['kettlebell'],
  kettlebells: ['kettlebell'],
  cable: ['cable'],
  machine: ['machine'],
  'leverage machine': ['machine'],
  'smith machine': ['machine'],
  assisted: ['machine'],
  'leg press': ['machine'],
  'leg curl': ['machine'],
  'leg extension': ['machine'],
  'hack squat': ['machine'],
  'pec deck': ['machine'],
  'glute ham developer': ['machine'],
  'body weight': ['bodyweight'],
  bodyweight: ['bodyweight'],
  none: ['bodyweight'],
  'dip station': ['bodyweight'],
  band: ['band'],
  bands: ['band'],
  'resistance band': ['band'],
  'loop band': ['band'],
  bench: ['bench'],
  'flat bench': ['bench'],
  'pull up bar': ['pull-up bar'],
  'pull-up bar': ['pull-up bar'],
  ...Object.fromEntries(CARDIO_MACHINES.map((m) => [m, ['cardio machine']])),
  // known, and "other" on purpose
  ...Object.fromEntries(
    [
      'plates',
      'sled',
      'rings',
      'suspension trainer',
      'stability ball',
      'medicine ball',
      'bosu ball',
      'platform',
      'weighted',
      'ab wheel',
      'battle rope',
      'jump rope',
      'plyo box',
      'slam ball',
      'wall ball',
      'cones',
      'hurdles',
      'stairs',
      'heavy bag',
      'sledgehammer',
      'sandbag',
      'climbing rope',
      'wrist roller',
      'assisted (towel)',
    ].map((w) => [w, ['other']]),
  ),
};

/** Column headers (lowercase, punctuation as spaces) for each field, best first. */
const COLUMNS = {
  name: ['name en', 'name', 'exercise', 'exercise name', 'title'],
  muscles: ['primary muscles', 'primary muscle', 'target', 'major muscle', 'main muscle', 'muscles', 'muscle', 'muscle group'],
  secondary: ['secondary muscles', 'secondary muscle', 'minor muscle', 'synergists'],
  bodyPart: ['body part', 'bodypart'],
  equipment: ['equipment'],
  category: ['category', 'exercise type', 'type'],
  force: ['force type', 'force'],
  bodyweight: ['is bodyweight'],
  intensity: ['intensity'],
};

// ---------- per-file fixes ----------

/**
 * Fixes for particular files (by output name): rows to leave out, and what to use instead for others, by the name in the list.
 * A row that's the same exercise as another entry is left out and its name becomes an alias of that entry (here, or in
 * library.ts for a hand-written one), so sets logged under it stay on that entry's chart. A new `name` keeps the old one as an alias.
 */
const FIXES: Record<string, { skip?: string[]; fix?: Record<string, { name?: string; aliases?: string[]; muscles?: string[]; mains?: number; equipment?: string[]; metric?: Metric; stretch?: boolean; plyometric?: Intensity }> }> = {
  exercises: {
    skip: [
      // the same as an entry under another name
      'bent-over barbell row', // barbell row
      'single-arm dumbbell row', // dumbbell row
      'dumbbell bench pull', // chest-supported dumbbell row
      'seated dumbbell shoulder press', // dumbbell shoulder press
      'seated smith machine shoulder press', // smith machine shoulder press
      'bodyweight overhead press', // pike push ups
      'straight-bar cable front raise', // cable front raise
      'kettlebell halo', // halo
      'single dumbbell svend press', // dumbbell svend press
      'dumbbell tricep extension', // overhead tricep extension
      'seated dumbbell tricep extension', // overhead tricep extension
      'barbell preacher curl', // preacher curl
      'bilateral dumbbell wrist curl', // dumbbell wrist curl
      'double dumbbell kickstand deadlift', // dumbbell kickstand deadlift
      'one-arm single-leg kettlebell romanian deadlift', // kettlebell single leg deadlift
      'jackknife sit-up', // v ups
      'v-sit', // boat pose
      'elliptical trainer', // elliptical
      'treadmill running', // treadmill
      'heel flicks', // butt kickers
      'chest dips', // dip
      'ez-bar lying triceps extension', // skull crusher
      'v-bar tricep pushdown', // tricep pushdown
      'v-bar lat pulldown', // close grip lat pulldown
      'ez-bar bench press', // close-grip ez-bar bench press
      'kettlebell squat', // goblet squat
      'plate-loaded seated dip machine', // seated dip machine
      'rings inverted row', // ring row
      'bent-arm ez-bar pullover', // ez bar pullover
      'floor kettlebell pullover', // kettlebell pullover
      'one arm dumbbell preacher curl', // dumbbell preacher curl
      'double kettlebell bicep curl', // kettlebell curl
      'one-arm single-leg dumbbell romanian deadlift', // single leg romanian deadlift
      'kettlebell offset reverse lunge and press', // kettlebell lunge press
      'double dumbbell overhead carry', // dumbbell overhead carry
      'double kettlebell overhead carry', // kettlebell overhead carry
      'hanging pike', // toes to bar
    ],
    fix: {
      // Listed with the chest and the front of the shoulder, but it's a straight-arm pull.
      'front lever': { muscles: ['lats', 'abs', 'rear delts', 'upper back', 'lower back', 'biceps'] },
      // Jumps and throws. This list has no intensity column.
      'box jump': { plyometric: 'medium' },
      'clap push-ups': { plyometric: 'medium' },
      'medicine ball side throw': { plyometric: 'low' },
      'medicine ball slam': { plyometric: 'low' },
      'plyo lunge': { plyometric: 'medium' },
      'plyo push-up': { plyometric: 'medium' },
      'kettlebell turkish get ups': { name: 'kettlebell turkish get-up' },
      // Names of the rows left out above or in the other list.
      'banded seated hip abduction': { aliases: ['leg pull apart'], muscles: ['glutes', 'abductors'] },
      'boat pose': { aliases: ['v-sit'] },
      'cable front raise': { aliases: ['straight-bar cable front raise'] },
      'chest-supported dumbbell row': { aliases: ['dumbbell bench pull'] },
      'close grip lat pulldown': { aliases: ['v-bar lat pulldown'] },
      'close-grip ez-bar bench press': { aliases: ['ez-bar bench press'] },
      'dumbbell kickstand deadlift': { aliases: ['double dumbbell kickstand deadlift'] },
      'dumbbell overhead carry': { aliases: ['double dumbbell overhead carry'] },
      'dumbbell preacher curl': { aliases: ['one arm dumbbell preacher curl'] },
      'dumbbell side bend': { aliases: ['standing oblique crunch'] },
      'dumbbell svend press': { aliases: ['single dumbbell svend press'] },
      'dumbbell tricep kickback': { aliases: ['tricep kick-back'] },
      'dumbbell wrist curl': { aliases: ['bilateral dumbbell wrist curl'] },
      'ez bar pullover': { aliases: ['bent-arm ez-bar pullover'] },
      'kettlebell curl': { aliases: ['double kettlebell bicep curl'] },
      'kettlebell lunge press': { aliases: ['kettlebell offset reverse lunge and press'] },
      'kettlebell overhead carry': { aliases: ['double kettlebell overhead carry'] },
      'kettlebell pullover': { aliases: ['floor kettlebell pullover'] },
      'kettlebell single leg deadlift': { aliases: ['one-arm single-leg kettlebell romanian deadlift'] },
      'lying leg raise': { aliases: ['leg raise'] },
      'pike push ups': { aliases: ['bodyweight overhead press'] },
      'pistol squat': { aliases: ['single leg squat'] },
      'preacher curl': { aliases: ['barbell preacher curl'] },
      'renegade row': { aliases: ['plank row'] },
      'ring row': { aliases: ['rings inverted row'] },
      'seated dip machine': { aliases: ['plate-loaded seated dip machine'] },
      'single leg romanian deadlift': { aliases: ['one-arm single-leg dumbbell romanian deadlift'] },
      'smith machine shoulder press': { aliases: ['seated smith machine shoulder press'] },
      'toes to bar': { aliases: ['hanging pike'] },
      'v ups': { aliases: ['jackknife sit-up'] },
    },
  },
  'grid-view': {
    skip: [
      // vague, or not one exercise
      'heart pump',
      'literally just jumping',
      'close to wide grip burnout',
      'side arm / lateral raise',
      'frogger',
      'touchdown',
      'monkey jump',
      'row',
      'box toe touch',
      'jumping jack push press',
      'weighted punches',
      // the same as an entry under another name
      'standing glute kickbaks', // glute kickback
      'single leg hip bridge', // single leg glute bridge
      'lateral band walk', // banded lateral walk
      'tricep overhead press', // overhead tricep extension
      'plank row', // renegade row
      'tricep kick-back', // dumbbell tricep kickback
      'single leg squat', // pistol squat
      'leg pull apart', // banded seated hip abduction
      'standing oblique crunch', // dumbbell side bend
      'leg raise', // lying leg raise
    ],
    fix: {
      'chest press': { muscles: ['chest', 'triceps', 'front delts'], equipment: ['dumbbell', 'machine'] },
      'shoulder press': { muscles: ['front delts', 'side delts', 'triceps', 'traps'], mains: 2 },
      'butt kickers': { aliases: ['heel flicks'] },
      'curtsey lunges': { name: 'curtsy lunge' },
      'straightup situp': { name: 'straight-arm sit-up' },
      'pushup walk': { name: 'push-up walk', muscles: ['chest', 'triceps', 'front delts', 'abs'], equipment: ['bodyweight'] },
      'plank jack': { muscles: ['cardio', 'abs'], equipment: ['bodyweight'] },
      'military plank': { name: 'plank up-down', muscles: ['abs', 'front delts', 'triceps', 'cardio'], equipment: ['bodyweight'] },
      'burpee broad jump': { muscles: ['cardio', 'quads', 'glutes', 'chest'], equipment: ['bodyweight'] },
      halo: { aliases: ['kettlebell halo'], muscles: ['shoulders', 'upper back', 'abs'], equipment: ['kettlebell', 'dumbbell'] },
      'deficit squat': { muscles: ['quads', 'glutes', 'adductors'], equipment: ['barbell', 'dumbbell'] },
      'donkey kick': { muscles: ['glutes', 'hamstrings'], equipment: ['bodyweight', 'band'] },
      'single arm clean and press': { muscles: ['front delts', 'glutes', 'hamstrings', 'triceps'], equipment: ['kettlebell', 'dumbbell'] },
      // Jumps. This list has no intensity column. Jump rope, jumping jacks and burpees stay cardio.
      bounds: { plyometric: 'medium' },
      'broad jump': { plyometric: 'low' },
      'jump lunges': { plyometric: 'medium' },
      skaters: { plyometric: 'low' },
      'situp and throw': { name: 'sit-up and throw', muscles: ['abs'], equipment: ['other'] },
      'squat jumps 180': { muscles: ['cardio', 'quads', 'glutes'], plyometric: 'medium' },
      'compass jump': { muscles: ['cardio', 'quads', 'glutes'], plyometric: 'low' },
      'star jump': { muscles: ['cardio', 'quads', 'glutes', 'shoulders'], plyometric: 'low' },
      'tuck jump': { muscles: ['cardio', 'quads', 'glutes'], plyometric: 'medium' },
      'seal jacks': { muscles: ['cardio', 'chest', 'shoulders'] },
      'knee drive': { muscles: ['cardio', 'abs'] },
      'crab crawl': { muscles: ['cardio', 'triceps', 'front delts', 'glutes'] },
    },
  },
};

// ---------- CSV ----------

/** RFC 4180: quoted fields, doubled quotes, newlines inside quotes. Drops a leading byte-order mark. */
export function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let field = '';
  let quoted = false;
  const s = text.replace(/^﻿/, '');
  for (let i = 0; i < s.length; i++) {
    const c = s[i]!;
    if (quoted) {
      if (c === '"' && s[i + 1] === '"') {
        field += '"';
        i++;
      } else if (c === '"') quoted = false;
      else field += c;
    } else if (c === '"') quoted = true;
    else if (c === ',') {
      row.push(field);
      field = '';
    } else if (c === '\n' || c === '\r') {
      if (c === '\r' && s[i + 1] === '\n') i++;
      row.push(field);
      rows.push(row);
      row = [];
      field = '';
    } else field += c;
  }
  if (field !== '' || row.length) {
    row.push(field);
    rows.push(row);
  }
  return rows.filter((r) => r.some((f) => f.trim() !== ''));
}

// ---------- conversion ----------

const NAME_OK = /^[\p{L}\p{N} '()/&.,+-]+$/u;
const words = (cell: string | undefined): string[] =>
  (cell ?? '')
    .split(/[|,;]/)
    .map((w) => w.trim().toLowerCase().replace(/_/g, ' ').replace(/\s+/g, ' '))
    .filter(Boolean);
const uniq = <T>(xs: T[]): T[] => [...new Set(xs)];
const header = (h: string) =>
  h
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();

/** Lowercase, single spaces, straight apostrophes; drops list-specific tags like "(male)" and "v. 2". */
export function cleanName(raw: string): string {
  return raw
    .replace(/[’‘]/g, "'")
    .replace(/\((male|female)\)/gi, '')
    .replace(/\bv\.\s*\d+\b/gi, '')
    .trim()
    .toLowerCase()
    .replace(/\s+/g, ' ');
}

export interface Report {
  rows: number;
  kept: number;
  skipped: { name: string; why: string }[];
  unknownMuscles: Map<string, number>;
  unknownEquipment: Map<string, number>;
}

export function convert(text: string, source: string, fixesFor = ''): { file: ExerciseFile; report: Report } {
  const [head, ...rows] = parseCsv(text);
  if (!head) throw new Error(`${source}: empty file`);
  const heads = head.map(header);
  const col = (k: keyof typeof COLUMNS): number => {
    for (const h of COLUMNS[k]) {
      const i = heads.indexOf(h);
      if (i >= 0) return i;
    }
    return -1;
  };
  const at = Object.fromEntries((Object.keys(COLUMNS) as (keyof typeof COLUMNS)[]).map((k) => [k, col(k)])) as Record<keyof typeof COLUMNS, number>;
  if (at.name < 0) throw new Error(`${source}: no exercise name column. Headers: ${head.join(', ')}. Add the header to COLUMNS.name.`);

  const fixes = FIXES[fixesFor] ?? {};
  const report: Report = { rows: rows.length, kept: 0, skipped: [], unknownMuscles: new Map(), unknownEquipment: new Map() };
  const bump = (m: Map<string, number>, w: string) => m.set(w, (m.get(w) ?? 0) + 1);
  const cell = (r: string[], i: number) => (i >= 0 ? r[i] : undefined);
  const muscleOf = (w: string): string[] => {
    const m = MUSCLE_WORDS[w];
    if (m === undefined) bump(report.unknownMuscles, w);
    return m ?? [];
  };
  const equipmentOf = (w: string): string[] => {
    const q = EQUIPMENT_WORDS[w] ?? (w.endsWith(' machine') ? ['machine'] : undefined);
    if (q === undefined) bump(report.unknownEquipment, w);
    return q ?? ['other'];
  };

  const out: ExerciseRow[] = [];
  const seen = new Set<string>();
  for (const r of rows) {
    const name = cleanName(cell(r, at.name) ?? '');
    const fix = fixes.fix?.[name];
    const called = fix?.name ?? name;
    const aliases = [...(called === name ? [] : [name]), ...(fix?.aliases ?? [])];
    if (fixes.skip?.includes(name)) {
      report.skipped.push({ name, why: 'left out (FIXES)' });
      continue;
    }
    if (name.length < 2 || name.length > 60 || !NAME_OK.test(name)) {
      report.skipped.push({ name, why: 'name the app would refuse' });
      continue;
    }
    if (seen.has(called)) {
      report.skipped.push({ name, why: 'listed twice' });
      continue;
    }

    const category = words(cell(r, at.category));
    const force = words(cell(r, at.force));
    const isCardio = category.includes('cardio');
    let stretch = category.some((c) => c === 'stretching' || c === 'mobility' || c === 'yoga');
    let muscles = uniq([...(isCardio ? ['cardio'] : []), ...words(cell(r, at.muscles)).flatMap(muscleOf), ...words(cell(r, at.secondary)).flatMap(muscleOf)]);
    if (muscles.length === 0) muscles = uniq(words(cell(r, at.bodyPart)).flatMap(muscleOf));
    // "full body" jumps and the like: conditioning, at least.
    if (muscles.length === 0 && category.some((c) => c.startsWith('plyo'))) muscles = ['cardio'];

    // The list's primary muscles are the main ones. A region ("legs") doesn't say which muscle is,
    // and cardio's main muscle is always cardio.
    const primary = words(cell(r, at.muscles)).map((w) => MUSCLE_WORDS[w] ?? []);
    let mains = isCardio || primary.some((ms) => ms.length > 1) ? 1 : Math.max(1, uniq(primary.flat()).length);

    const rawEquipment = words(cell(r, at.equipment));
    const flagged = cell(r, at.bodyweight)?.trim().toLowerCase() === 'true';
    let equipment = uniq(rawEquipment.flatMap(equipmentOf));
    if (equipment.length === 0) equipment = ['bodyweight'];
    if (/\bbench\b/.test(name) && !equipment.includes('bench')) equipment.push('bench');

    // How it's logged: holds, stretches and cardio by time; jumps and unloaded moves by reps.
    const noLoad = equipment.every((q) => ['bodyweight', 'pull-up bar', 'bench', 'band'].includes(q)) || (flagged && rawEquipment.length === 0);
    const loadedOther = /medicine|wall ball|sled|plate|slam|wrist roller|sandbag|svend|rope/.test(name);
    let metric: Metric;
    if (isCardio || stretch || force.includes('static')) metric = 'time';
    else if (at.force < 0 && /\b(hold|stretch|pose|hang|carry)$/.test(name)) metric = 'time';
    else if (category.some((c) => c.startsWith('plyo'))) metric = 'reps_only';
    else if (/\bweighted\b/.test(name)) metric = 'weight_reps';
    else if (noLoad || (equipment.every((q) => q === 'other' || q === 'bodyweight' || q === 'band') && !loadedOther)) metric = 'reps_only';
    else metric = 'weight_reps';

    let plyometric = INTENSITIES.find((i) => i === cell(r, at.intensity)?.trim().toLowerCase());

    if (fix) {
      if (fix.muscles) {
        muscles = fix.muscles;
        mains = fix.mains ?? 1;
      }
      equipment = fix.equipment ?? equipment;
      metric = fix.metric ?? metric;
      if (fix.stretch !== undefined) stretch = fix.stretch;
      plyometric = fix.plyometric ?? plyometric;
    }
    muscles = muscles.slice(0, 6);
    mains = Math.min(mains, muscles.length);
    equipment = uniq(equipment).slice(0, 4);
    if (muscles.length === 0) {
      report.skipped.push({ name, why: 'no muscles we know' });
      continue;
    }
    seen.add(called);
    out.push({ name: called, ...(aliases.length ? { aliases } : {}), metric, muscles, ...(mains > 1 ? { mains } : {}), equipment, ...(stretch ? { stretch: true } : {}), ...(plyometric ? { plyometric } : {}) });
  }
  out.sort((a, b) => a.name.localeCompare(b.name));
  report.kept = out.length;
  return { file: { format: FORMAT, source, exercises: out }, report };
}

/** One exercise per line: readable diffs, and the file stays small. */
export function serialize(file: ExerciseFile): string {
  const lines = file.exercises.map((x) => `    ${JSON.stringify(x)}`);
  return `{\n  "format": ${JSON.stringify(file.format)},\n  "source": ${JSON.stringify(file.source)},\n  "exercises": [\n${lines.join(',\n')}\n  ]\n}\n`;
}

export const outputName = (csvPath: string): string =>
  basename(csvPath)
    .replace(/\.csv$/i, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');

// ---------- command line ----------

function main(args: string[]) {
  const outDir = join(import.meta.dirname, '..', 'src', 'data', 'exercises');
  if (args.length === 0) {
    console.error('usage: pnpm import-exercises <file.csv> [more.csv ...]');
    process.exit(1);
  }
  mkdirSync(outDir, { recursive: true });
  for (const path of args) {
    const name = outputName(path);
    const { file, report } = convert(readFileSync(path, 'utf8'), basename(path), name);
    const dest = join(outDir, `${name}.json`);
    writeFileSync(dest, serialize(file));
    console.log(`${basename(path)} → src/data/exercises/${name}.json: ${report.kept} of ${report.rows} rows`);
    const why = new Map<string, string[]>();
    for (const s of report.skipped) why.set(s.why, [...(why.get(s.why) ?? []), s.name]);
    for (const [w, names] of why) console.log(`  ${names.length} skipped, ${w}: ${names.slice(0, 8).join(', ')}${names.length > 8 ? ', ...' : ''}`);
    const list = (m: Map<string, number>) => [...m].map(([w, n]) => `${w} (${n})`).join(', ');
    if (report.unknownMuscles.size) console.log(`  muscle words not known (add to MUSCLE_WORDS): ${list(report.unknownMuscles)}`);
    if (report.unknownEquipment.size) console.log(`  equipment words not known, used "other" (add to EQUIPMENT_WORDS): ${list(report.unknownEquipment)}`);
  }
  console.log('To use a new file in the app, add it to SOURCES in src/domain/catalog.ts.');
}

if (import.meta.main) main(process.argv.slice(2));
