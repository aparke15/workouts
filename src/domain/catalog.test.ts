import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import * as script from '../../scripts/import-exercises';
import { SOURCES, importedEntries, looseKey, type ExerciseFile } from './catalog';
import { BUILT_IN, EQUIPMENT, findInLibrary, historyKey, INTENSITIES, MUSCLES, isValidLibraryName, type LibraryEntry } from './library';

const dir = new URL('../data/exercises/', import.meta.url);
const files = readdirSync(dir).filter((f) => f.endsWith('.json'));

describe('converted exercise lists', () => {
  it.each(files)('%s is valid, sorted, and as the converter writes it', (f) => {
    const text = readFileSync(new URL(f, dir), 'utf8');
    const file = JSON.parse(text) as ExerciseFile;
    expect(file.format).toBe('workout-guy/exercises@1');
    expect(text).toBe(script.serialize(file));
    const names = file.exercises.map((x) => x.name);
    expect(names).toEqual([...new Set(names)].sort((a, b) => a.localeCompare(b)));
    for (const x of file.exercises) {
      expect(Object.keys(x).filter((k) => !['aliases', 'mains', 'stretch', 'plyometric'].includes(k)).sort(), x.name).toEqual(['equipment', 'metric', 'muscles', 'name']);
      expect(isValidLibraryName(x.name) && x.name === x.name.toLowerCase(), x.name).toBe(true);
      expect(['weight_reps', 'reps_only', 'time'], x.name).toContain(x.metric);
      expect(x.muscles.length, x.name).toBeGreaterThan(0);
      expect(x.muscles.length, x.name).toBeLessThanOrEqual(6);
      if (x.aliases !== undefined) expect(x.aliases.length > 0 && x.aliases.every((a) => isValidLibraryName(a) && a === a.toLowerCase()), x.name).toBe(true);
      if (x.mains !== undefined) expect(x.mains > 1 && x.mains <= x.muscles.length, x.name).toBe(true);
      if (x.stretch !== undefined) expect(x.stretch, x.name).toBe(true);
      if (x.plyometric !== undefined) expect(INTENSITIES, x.name).toContain(x.plyometric);
      expect(x.equipment.length, x.name).toBeLessThanOrEqual(4);
      expect(
        x.muscles.every((m) => (MUSCLES as readonly string[]).includes(m)),
        x.name,
      ).toBe(true);
      expect(
        x.equipment.every((q) => (EQUIPMENT as readonly string[]).includes(q)),
        x.name,
      ).toBe(true);
    }
  });

  it('every other name in a list reaches the library, and finds its own entry', () => {
    const listed = SOURCES.flatMap((s) => s.exercises.flatMap((x) => (x.aliases ?? []).map((a) => [a, x.name])));
    expect(listed.length).toBeGreaterThan(0);
    expect(listed.map(([a]) => [a, findInLibrary(a!, BUILT_IN)?.name])).toEqual(listed);
  });

  it('the converter uses the same muscle and equipment lists as the app', () => {
    expect(script.MUSCLES).toEqual([...MUSCLES]);
    expect(script.EQUIPMENT).toEqual([...EQUIPMENT]);
  });

  it('the plyometrics list is what its CSV converts to, and every entry reaches the library', () => {
    const csv = readFileSync(new URL('../../docs/plyometrics/plyometrics.csv', import.meta.url), 'utf8');
    const { file, report } = script.convert(csv, 'plyometrics.csv', 'plyometrics');
    expect(readFileSync(new URL('plyometrics.json', dir), 'utf8')).toBe(script.serialize(file));
    expect([report.skipped, report.unknownMuscles.size, report.unknownEquipment.size]).toEqual([[], 0, 0]);
    const names = new Set(BUILT_IN.map((x) => x.name));
    expect(file.exercises.filter((x) => !names.has(x.name) || !x.plyometric)).toEqual([]);
  });

  it('every source the app uses is a converted file', () => {
    const sources = files.map((f) => (JSON.parse(readFileSync(new URL(f, dir), 'utf8')) as ExerciseFile).source);
    for (const s of SOURCES) expect(sources).toContain(s.source);
  });
});

describe('import-exercises', () => {
  it('tells the delts, and the traps and the rest of the upper back, apart', () => {
    const csv = [
      'name,category,primary_muscles,secondary_muscles',
      'upright row,strength,lateral_deltoid|trapezius,anterior_deltoid',
      'reverse fly,strength,posterior_deltoid|rhomboids,trapezius',
      'some press,strength,shoulders,', // doesn't say which part
    ].join('\n');
    const of = Object.fromEntries(script.convert(csv, 'x.csv').file.exercises.map((x) => [x.name, x.muscles]));
    expect(of).toEqual({ 'upright row': ['side delts', 'traps', 'front delts'], 'reverse fly': ['rear delts', 'upper back', 'traps'], 'some press': ['shoulders'] });
  });

  it("knows the app's own muscle names, and never has more main muscles than muscles", () => {
    const csv = ['name,category,primary_muscles', ...MUSCLES.map((m) => `works ${m},strength,${m.replace(/ /g, '_')}`), 'everything,strength,chest|front_delts|side_delts|biceps|triceps|lats|abs'].join('\n');
    const { file, report } = script.convert(csv, 'x.csv');
    const of = Object.fromEntries(file.exercises.map((x) => [x.name, x]));
    expect(report.unknownMuscles.size).toBe(0);
    for (const m of MUSCLES) expect(of[`works ${m}`]!.muscles).toEqual([m]);
    expect(of['everything']).toMatchObject({ mains: 6, muscles: { length: 6 } });
  });

  it('keeps how many muscles are main ones', () => {
    const csv = [
      'name,category,primary_muscles,secondary_muscles',
      'squat,strength,gluteus_maximus|quadriceps,hamstrings',
      'hammer curl,strength,biceps_brachii|brachialis,forearm_flexors', // both are biceps
      'air bike,cardio,hamstrings|quadriceps,',
      'step over,strength,legs,calves', // a region, not a main muscle
    ].join('\n');
    const of = Object.fromEntries(script.convert(csv, 'x.csv').file.exercises.map((x) => [x.name, x.mains]));
    expect(of).toEqual({ squat: 2, 'hammer curl': undefined, 'air bike': undefined, 'step over': undefined });
  });

  it('parses quoted fields, doubled quotes, newlines in quotes, CRLF and a byte-order mark', () => {
    expect(script.parseCsv('﻿a,b\r\n"x, y","say ""hi""\nthere"\r\n\r\nlast,\n')).toEqual([
      ['a', 'b'],
      ['x, y', 'say "hi"\nthere'],
      ['last', ''],
    ]);
  });

  it('maps a detailed list: main then secondary muscles, equipment, and how each is logged', () => {
    const csv = [
      'id,name_en,category,force_type,equipment,body_part,primary_muscles,secondary_muscles,is_bodyweight,description_en',
      'a,Cable Fly,strength,push,cable,chest,pectoralis_major,anterior_deltoid,False,"long text, never kept"',
      'b,Wall Sit,strength,static,,upper_legs,quadriceps,gluteus_maximus,True,x',
      'c,Pike Push Ups,strength,push,,shoulders,anterior_deltoid,triceps_brachii|pancreas,True,x',
      'd,Weighted Dips,strength,push,dip_station,chest,pectoralis_major,triceps_brachii,False,x',
      'e,Pigeon Stretch,stretching,static,,upper_legs,gluteus_maximus,hip_flexors,True,x',
      'f,Rowing,cardio,pull,rower,full_body,latissimus_dorsi,,False,x',
      'g,Incline Bench Sit-Up,strength,pull,mystery_gadget,core,rectus_abdominis,,False,x',
      'h,<b>bad</b>,strength,push,,chest,pectoralis_major,,True,x',
      'i,Cable Fly,strength,push,cable,chest,pectoralis_major,,False,x',
    ].join('\n');
    const { file, report } = script.convert(csv, 'detailed.csv');
    const by = Object.fromEntries(file.exercises.map((x) => [x.name, x]));
    expect(by['cable fly']).toEqual({ name: 'cable fly', metric: 'weight_reps', muscles: ['chest', 'front delts'], equipment: ['cable'] });
    expect(by['wall sit']).toMatchObject({ metric: 'time', muscles: ['quads', 'glutes'], equipment: ['bodyweight'] });
    expect(by['wall sit']!.stretch).toBeUndefined();
    expect(by['pike push ups']).toMatchObject({ metric: 'reps_only', muscles: ['front delts', 'triceps'] });
    expect(by['weighted dips']!.metric).toBe('weight_reps');
    expect(by['pigeon stretch']).toMatchObject({ metric: 'time', muscles: ['glutes'], stretch: true });
    expect(by['rowing']).toMatchObject({ metric: 'time', muscles: ['cardio', 'lats'], equipment: ['cardio machine'] });
    expect(by['incline bench sit-up']!.equipment).toEqual(['other', 'bench']);
    expect(report.skipped).toEqual([
      { name: '<b>bad</b>', why: 'name the app would refuse' },
      { name: 'cable fly', why: 'listed twice' },
    ]);
    expect([...report.unknownMuscles.keys()]).toEqual(['pancreas']);
    expect([...report.unknownEquipment.keys()]).toEqual(['mystery gadget']);
    expect(JSON.stringify(file)).not.toContain('never kept');
  });

  it('maps a simple list with coarse muscle groups and its own column names', () => {
    const csv = [
      'Exercise,Equipment,Exercise Type,Major Muscle,Minor Muscle',
      'Goblet Squat,"Kettlebells,Dumbbells",Weight,Legs,Adductors',
      'Box Jump (male),Platform,Plyo,Full Body,',
    ].join('\n');
    const { file } = script.convert(csv, 'simple.csv');
    expect(file.exercises).toEqual([
      { name: 'box jump', metric: 'reps_only', muscles: ['cardio'], equipment: ['other'] },
      { name: 'goblet squat', metric: 'weight_reps', muscles: ['quads', 'glutes', 'adductors'], equipment: ['kettlebell', 'dumbbell'] },
    ]);
  });

  it('marks stretching, mobility and yoga rows as stretches, not strength holds or cardio', () => {
    const csv = [
      'name,category,force_type,primary_muscles',
      'Hip Opener,stretching,static,glutes',
      'Spine Flow,mobility,dynamic,lower_back',
      'Sun Bend,yoga,static,hamstrings',
      'Static Hold,strength,static,quads',
      'Easy Jog,cardio,dynamic,quads',
    ].join('\n');
    const of = Object.fromEntries(script.convert(csv, 'x.csv').file.exercises.map((x) => [x.name, x.stretch]));
    expect(of).toEqual({
      'hip opener': true,
      'spine flow': true,
      'sun bend': true,
      'static hold': undefined,
      'easy jog': undefined,
    });
  });

  it('leaves out a merged row, keeps its name on the kept one, and keeps the old name of a renamed one', () => {
    const csv = ['name,equipment,target', 'halo,kettlebell,shoulders', 'leg raise,,abs', 'military plank,,abs', 'plain row,cable,lats'].join('\n');
    const { file, report } = script.convert(csv, 'Grid view.csv', 'grid-view');
    expect(file.exercises.map((x) => [x.name, x.aliases])).toEqual([
      ['halo', ['kettlebell halo']],
      ['plain row', undefined],
      ['plank up-down', ['military plank']],
    ]);
    expect(report.skipped).toEqual([{ name: 'leg raise', why: 'left out (FIXES)' }]);
  });

  it('says which column it needs when there is no name', () => {
    expect(() => script.convert('foo,bar\n1,2', 'odd.csv')).toThrow(/no exercise name column. Headers: foo, bar/);
  });

  it('names the output after the file', () => {
    expect(script.outputName('local-assets/Grid view.csv')).toBe('grid-view');
  });
});

describe('importedEntries', () => {
  const e = (name: string, equipment: LibraryEntry['equipment'] = ['barbell'], aliases?: string[]): LibraryEntry => ({
    name,
    metric: 'weight_reps',
    muscles: ['quads'],
    equipment,
    aliases,
  });
  const file = (...names: string[]): ExerciseFile => ({ format: 'workout-guy/exercises@1', source: 'x', exercises: names.map((n) => e(n)) });

  it('drops names a hand-written entry, its alias, its equipment + name, or an earlier file already has', () => {
    const curated = [e('deadlift', ['barbell'], ['conventional deadlift']), e('push-up', ['bodyweight'])];
    const got = importedEntries(curated, [
      file('Deadlift', 'barbell deadlift', 'conventional deadlifts', 'push ups', 'trap bar deadlift', 'zercher squat'),
      file('zercher squats', 'pistol squat'),
    ]).map((x) => x.name);
    expect(got).toEqual(['trap bar deadlift', 'zercher squat', 'pistol squat']);
  });

  it("drops another entry's old name from any list, but not an entry whose own old name reads the same", () => {
    const got = importedEntries([], [file('leg raise', 'sit-up'), { ...file(), exercises: [e('lying leg raise', ['bodyweight'], ['leg raise']), e('sit-up and throw', ['other'], ['situp and throw'])] }]);
    expect(got.map((x) => [x.name, x.aliases])).toEqual([
      ['sit-up', undefined],
      ['lying leg raise', ['leg raise']],
      ['sit-up and throw', ['situp and throw']],
    ]);
  });

  it('keeps the stretch mark from imported files', () => {
    const src: ExerciseFile = {
      format: 'workout-guy/exercises@1',
      source: 'x',
      exercises: [
        { name: 'hip stretch', metric: 'time', muscles: ['glutes'], equipment: ['bodyweight'], stretch: true },
        { name: 'wall hold', metric: 'time', muscles: ['quads'], equipment: ['bodyweight'] },
      ],
    };
    const got = Object.fromEntries(importedEntries([], [src]).map((x) => [x.name, x.stretch]));
    expect(got).toEqual({ 'hip stretch': true, 'wall hold': undefined });
  });

  it('marks jumps and throws in every list, and leaves cardio and barbell lifts alone', () => {
    const mark = (n: string) => BUILT_IN.find((x) => x.name === n)!.plyometric;
    expect(['pogo jump', 'box jump', 'depth jump', 'jump squats', 'tuck jump', 'medicine ball slam'].map(mark)).toEqual(['low', 'medium', 'high', 'low', 'medium', 'low']);
    expect(['jump rope', 'jumping jacks', 'burpees', 'back squat', 'clean', 'pistol squat'].map(mark)).toEqual(Array(6).fill(undefined));
    expect(script.INTENSITIES).toEqual(INTENSITIES);
  });

  // Every name taken out of the catalog on 2026-12-29, and the one its history moved to.
  it.each([
    ['bent-over barbell row', 'barbell row'],
    ['single-arm dumbbell row', 'dumbbell row'],
    ['dumbbell bench pull', 'chest-supported dumbbell row'],
    ['plank row', 'renegade row'],
    ['seated dumbbell shoulder press', 'dumbbell shoulder press'],
    ['seated smith machine shoulder press', 'smith machine shoulder press'],
    ['bodyweight overhead press', 'pike push ups'],
    ['straight-bar cable front raise', 'cable front raise'],
    ['kettlebell halo', 'halo'],
    ['single dumbbell svend press', 'dumbbell svend press'],
    ['dumbbell tricep extension', 'overhead tricep extension'],
    ['seated dumbbell tricep extension', 'overhead tricep extension'],
    ['tricep kick-back', 'dumbbell tricep kickback'],
    ['barbell preacher curl', 'preacher curl'],
    ['bilateral dumbbell wrist curl', 'dumbbell wrist curl'],
    ['double dumbbell kickstand deadlift', 'dumbbell kickstand deadlift'],
    ['one-arm single-leg kettlebell romanian deadlift', 'kettlebell single leg deadlift'],
    ['single leg squat', 'pistol squat'],
    ['leg pull apart', 'banded seated hip abduction'],
    ['standing oblique crunch', 'dumbbell side bend'],
    ['jackknife sit-up', 'v ups'],
    ['leg raise', 'lying leg raise'],
    ['v-sit', 'boat pose'],
    ['elliptical trainer', 'elliptical'],
    ['treadmill running', 'treadmill'],
    ['heel flicks', 'butt kickers'],
    ['chest dips', 'dip'],
    ['ez-bar lying triceps extension', 'skull crusher'],
    ['v-bar tricep pushdown', 'tricep pushdown'],
    ['v-bar lat pulldown', 'close grip lat pulldown'],
    ['ez-bar bench press', 'close-grip ez-bar bench press'],
    ['kettlebell squat', 'goblet squat'],
    ['plate-loaded seated dip machine', 'seated dip machine'],
    ['rings inverted row', 'ring row'],
    ['bent-arm ez-bar pullover', 'ez bar pullover'],
    ['floor kettlebell pullover', 'kettlebell pullover'],
    ['one arm dumbbell preacher curl', 'dumbbell preacher curl'],
    ['double kettlebell bicep curl', 'kettlebell curl'],
    ['one-arm single-leg dumbbell romanian deadlift', 'single leg romanian deadlift'],
    ['kettlebell offset reverse lunge and press', 'kettlebell lunge press'],
    ['double dumbbell overhead carry', 'dumbbell overhead carry'],
    ['double kettlebell overhead carry', 'kettlebell overhead carry'],
    ['hanging pike', 'toes to bar'],
    ['straightup situp', 'straight-arm sit-up'],
    ['situp and throw', 'sit-up and throw'],
    ['pushup walk', 'push-up walk'],
    ['curtsey lunges', 'curtsy lunge'],
    ['kettlebell turkish get ups', 'kettlebell turkish get-up'],
    ['military plank', 'plank up-down'],
  ])('%s is now %s: found by either name, with one history', (old, name) => {
    expect(BUILT_IN.filter((x) => x.name === old)).toEqual([]);
    const entry = findInLibrary(old, BUILT_IN)!;
    expect(entry.name).toBe(name);
    expect(historyKey(old, entry.metric)).toBe(name);
    expect(historyKey(name, entry.metric)).toBe(name);
  });

  it('keys loosely', () => {
    expect(looseKey('Push-Ups')).toBe(looseKey('push up'));
    expect(looseKey("Farmer's Walk")).toBe(looseKey('farmers walk'));
    expect(looseKey('press')).not.toBe(looseKey('pres'));
  });
});
