import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { BUILTIN_TEMPLATES } from '../db/templates';
import { BUILT_IN, EQUIPMENT, MUSCLES, findInLibrary, isValidLibraryName, libraryKey, mainMuscles, mergeLibrary, parseSharedEntry, parseSuggestion, pickMains, pickMuscles, restart, searchLibrary, similarTo, type Muscle, type MusclePick, type SharedEntry } from './library';
import type { Metric, ProgressionType } from './types';

const shared = (name: string, extra: Partial<SharedEntry> = {}): SharedEntry => ({
  id: name,
  name,
  metric: 'weight_reps',
  muscles: [],
  equipment: [],
  status: 'approved',
  mine: false,
  ...extra,
});

describe('built-in library', () => {
  it('has one entry per name and alias, all valid', () => {
    const seen = new Set<string>();
    for (const e of BUILT_IN) {
      expect(isValidLibraryName(e.name), e.name).toBe(true);
      expect(e.muscles.length).toBeGreaterThan(0);
      for (const n of [e.name, ...(e.aliases ?? [])]) {
        expect(seen.has(libraryKey(n)), n).toBe(false);
        seen.add(libraryKey(n));
      }
    }
  });

  it('covers every exercise in the built-in templates, logged the same way', () => {
    for (const t of BUILTIN_TEMPLATES) {
      for (const d of t.days) {
        for (const x of d.exercises ?? []) {
          // A timer isn't a catalog entry.
          if (x.name === 'cardio of your choice' || x.metric === 'interval') continue;
          expect(findInLibrary(x.name, BUILT_IN)?.metric, x.name).toBe(x.metric);
        }
      }
    }
  });

  it('keeps the stretch mark on imported stretches, not timed strength holds or cardio', () => {
    expect(findInLibrary('pigeon stretch', BUILT_IN)?.stretch).toBe(true);
    expect(findInLibrary('cat-cow', BUILT_IN)?.stretch).toBe(true);
    expect(findInLibrary('plank', BUILT_IN)?.stretch).toBeUndefined();
    expect(findInLibrary('wall sit', BUILT_IN)?.stretch).toBeUndefined();
    expect(findInLibrary('treadmill', BUILT_IN)?.stretch).toBeUndefined();
  });

  it('uses the same muscle and equipment lists as the server', () => {
    const sql = readFileSync(new URL('../../supabase/schema.sql', import.meta.url), 'utf8').replace(/\s+/g, ' ');
    expect(sql).toContain(`array[${MUSCLES.map((m) => `'${m}'`).join(', ')}]`);
    expect(sql).toContain(`array[${EQUIPMENT.map((m) => `'${m}'`).join(', ')}]`);
  });
});

describe('search', () => {
  it('ranks exact, then prefix, then word, then anywhere; aliases count', () => {
    const names = (q: string) => searchLibrary(q, BUILT_IN).map((e) => e.name);
    expect(names('squat')[0]).toBe('back squat'); // its alias "squat" is exact
    expect(names('bench')[0]).toBe('bench press');
    expect(names('rdl')[0]).toBe('romanian deadlift');
    expect(names('db row')).toEqual([]);
    expect(names('row').slice(0, 3)).toEqual(['barbell row', 'dumbbell row', 'seated cable row']);
    expect(searchLibrary('row', BUILT_IN, 50).map((e) => e.name)).toContain('rowing machine');
    expect(names('pull up')[0]).toBe('pull-up');
    expect(names('  ')).toEqual([]);
  });

  it('merges shared entries behind built-ins, approved before pending', () => {
    const all = mergeLibrary([shared('Squat'), shared('tyre flip', { status: 'pending', mine: true }), shared('Tyre Flip')]);
    expect(all.filter((e) => libraryKey(e.name) === 'squat')).toHaveLength(0);
    const z = all.filter((e) => libraryKey(e.name) === 'tyre flip');
    expect(z).toEqual([expect.objectContaining({ status: 'approved' })]);
  });
});

describe('parseSharedEntry', () => {
  it('keeps well-formed entries and drops anything else', () => {
    expect(parseSharedEntry({ id: '1', name: 'sled push', metric: 'time', muscles: ['quads'], equipment: ['other'], status: 'approved', mine: false })).toMatchObject({
      name: 'sled push',
    });
    expect(parseSharedEntry({ id: '1', name: 'sled push', metric: 'time', muscles: 'quads', equipment: [], status: 'approved' })).toBeUndefined();
    expect(parseSharedEntry({ id: '1', name: '<b>x</b>', metric: 'time', muscles: [], equipment: [], status: 'approved' })).toBeUndefined();
    expect(parseSharedEntry({ id: '1', name: 'fine', metric: 'time', muscles: [], equipment: [], status: 'rejected' })).toBeUndefined();
    expect(parseSharedEntry(null)).toBeUndefined();
  });

  it('keeps an entry with a muscle only a newer version of the app knows, without that muscle', () => {
    const e = parseSharedEntry({ id: '1', name: 'sled push', metric: 'time', muscles: ['quads', 'spleen', 'glutes'], equipment: [], status: 'approved' });
    expect(e?.muscles).toEqual(['quads', 'glutes']);
  });

  it('keeps a valid how-to and drops an invalid one without dropping the entry', () => {
    const howto = { setup: ['stand tall'], steps: ['press up'], cues: ['brace core'], mistakes: ['leaning back'] };
    expect(parseSharedEntry({ id: '1', name: 'landmine press', metric: 'weight_reps', muscles: ['front delts'], equipment: ['barbell'], status: 'approved', mine: false, howto })).toMatchObject({
      name: 'landmine press',
      howto,
    });
    const bad = parseSharedEntry({
      id: '2',
      name: 'landmine press',
      metric: 'weight_reps',
      muscles: ['front delts'],
      equipment: ['barbell'],
      status: 'approved',
      mine: false,
      howto: { steps: ['see https://example.com'] },
    });
    expect(bad).toBeDefined();
    expect(bad?.howto).toBeUndefined();
  });

  it('reads how many muscles are main ones, not counting ones it does not know', () => {
    const mains = (n: unknown, muscles = ['quads', 'spleen', 'glutes', 'abs']) => {
      const e = parseSharedEntry({ id: '1', name: 'sled push', metric: 'time', muscles, mains: n, equipment: [], status: 'approved' })!;
      // Kept on the phone as JSON and read back the same.
      expect(parseSharedEntry(JSON.parse(JSON.stringify(e)))).toEqual(e);
      return mainMuscles(e);
    };
    expect(mains(undefined)).toEqual(['quads']); // a server from before mains
    expect(mains(3)).toEqual(['quads', 'glutes']);
    expect(mains(99)).toEqual(['quads', 'glutes', 'abs']);
    expect(mains('2')).toEqual(['quads']);
    expect(mains(-1)).toEqual(['quads']);
    // The main muscle is one this version doesn't know: the others are still only others.
    expect(mains(1, ['spleen', 'glutes'])).toEqual([]);
  });
});

describe('parseSuggestion', () => {
  const row = { id: '1', name: '<sled> push', metric: 'time', muscles: ['quads', 'glutes'], mains: 2, equipment: [], suggested_by: '3' };
  it('keeps a name that needs fixing, the main muscles and how many suggested it', () => {
    expect(parseSuggestion(row)).toEqual({ id: '1', name: '<sled> push', metric: 'time', muscles: ['quads', 'glutes'], mains: 2, equipment: [], suggestedBy: 3 });
    expect(parseSuggestion(null)).toBeUndefined();
  });

  it('leaves out one with a muscle this version does not know: approving it would lose the muscle', () => {
    expect(parseSuggestion({ ...row, muscles: ['quads', 'spleen'] })).toBeUndefined();
  });

  it('keeps a suggested how-to on a pending suggestion', () => {
    const howto = { setup: [], steps: ['press up'], cues: ['brace'], mistakes: [] };
    expect(parseSuggestion({ ...row, howto })).toMatchObject({ name: '<sled> push', howto });
  });
});

describe('picking muscles', () => {
  it('keeps main ones first, and always at least one', () => {
    let p: MusclePick = { muscles: [] };
    p = pickMuscles(p, ['quads']);
    p = pickMuscles(p, ['quads', 'abs']);
    p = pickMuscles(p, ['quads', 'abs', 'glutes']);
    expect(mainMuscles(p)).toEqual(['quads']);
    p = pickMains(p, ['quads', 'glutes']);
    expect(p).toEqual({ muscles: ['quads', 'glutes', 'abs'], mains: 2 });
    p = pickMains(p, ['glutes']);
    expect(p).toEqual({ muscles: ['glutes', 'quads', 'abs'], mains: 1 });
    expect(pickMains(p, [])).toBe(p);
    // Taking out the only main one makes the next muscle main.
    expect(pickMuscles(p, ['quads', 'abs'])).toEqual({ muscles: ['quads', 'abs'], mains: 1 });
    expect(pickMuscles(p, [])).toEqual({ muscles: [], mains: 1 });
  });
});

describe('restart', () => {
  const blank = { name: '', metric: 'weight_reps' as Metric, repRange: '8-12', restSeconds: 90, progression: { type: 'double_progression' as ProgressionType, increment: 5, unit: 'lb' as const } };
  const start = (x: typeof blank) => [x.metric, x.repRange, x.restSeconds, x.progression.type];

  it('gives a jump few reps, a long rest and no progression, and takes them back for a lift', () => {
    const depth = restart(blank, { name: 'Depth  Jump', metric: 'reps_only' }, BUILT_IN);
    expect(start(depth)).toEqual(['reps_only', '2-3', 180, 'none']);
    const box = restart(depth, { name: 'box jump' }, BUILT_IN);
    expect(start(box)).toEqual(['reps_only', '4-6', 120, 'none']);
    expect(start(restart(box, { name: 'pogo jump' }, BUILT_IN))).toEqual(['reps_only', '10-15', 60, 'none']);
    expect(start(restart(depth, { name: 'back squat', metric: 'weight_reps' }, BUILT_IN))).toEqual(['weight_reps', '8-12', 90, 'double_progression']);
    // A timed drill keeps the time range; a timer keeps its own.
    expect(start(restart(blank, { name: 'skaters', metric: 'time' }, BUILT_IN))).toEqual(['time', '30s-45s', 60, 'none']);
    expect(start(restart(depth, { metric: 'interval' }, BUILT_IN))).toEqual(['interval', '1', 90, 'double_progression']);
  });

  it("keeps what was changed by hand, and an ordinary exercise's start is as it was", () => {
    const mine = { ...blank, repRange: '5', restSeconds: 45 };
    expect(start(restart(mine, { name: 'trap bar jump' }, BUILT_IN))).toEqual(['weight_reps', '5', 45, 'none']);
    expect(restart(blank, { name: 'back squat' }, BUILT_IN)).toEqual({ ...blank, name: 'back squat' });
  });
});

describe('similarTo', () => {
  it('suggests jumps only for jumps, and never for anything else', () => {
    for (const x of BUILT_IN) for (const s of similarTo(x.name, BUILT_IN)) expect(!s.plyometric, `${x.name} → ${s.name}`).toBe(!x.plyometric);
    for (const n of ['depth jump', 'trap bar jump', 'hack squat', 'pistol squat']) expect(similarTo(n, BUILT_IN), n).toHaveLength(5);
  });


  it('suggests swaps logged the same way that work the same main muscle', () => {
    const names = similarTo('bench press', BUILT_IN).map((e) => e.name);
    expect(names[0]).toBe('dumbbell bench press');
    expect(names).toContain('incline dumbbell press');
    expect(names).not.toContain('push-up'); // reps only
    expect(names).not.toContain('bench press');
    expect(similarTo('no such thing', BUILT_IN)).toEqual([]);
    // Any main muscle will do, not just the first listed; sharing all of them ranks first.
    const e = (name: string, muscles: Muscle[], mains?: number) => ({ name, metric: 'weight_reps' as const, muscles, mains, equipment: [] });
    const list = [e('a', ['glutes', 'quads'], 2), e('b', ['quads']), e('c', ['quads', 'glutes'], 2), e('d', ['abs'])];
    expect(similarTo('a', list).map((x) => x.name)).toEqual(['c', 'b']);
    // "shoulders" is any of the delts; cardio matches cardio.
    const delts = [e('a', ['shoulders']), e('b', ['side delts']), e('c', ['front delts']), e('d', ['cardio']), e('f', ['cardio'])];
    expect(similarTo('a', delts).map((x) => x.name)).toEqual(['b', 'c']);
    expect(similarTo('b', delts).map((x) => x.name)).toEqual(['a']);
    expect(similarTo('d', delts).map((x) => x.name)).toEqual(['f']);
    // The same main muscles count for more than any number of shared others.
    const busy = [e('a', ['quads', 'glutes', 'abs', 'lower back', 'hamstrings'], 2), e('b', ['quads', 'abs', 'lower back', 'hamstrings']), e('c', ['quads', 'glutes'], 2)];
    expect(similarTo('a', busy).map((x) => x.name)).toEqual(['c', 'b']);
  });
});
