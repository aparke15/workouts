import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { BUILTIN_TEMPLATES } from '../db/templates';
import { BUILT_IN, EQUIPMENT, MUSCLES, findInLibrary, isValidLibraryName, libraryKey, mergeLibrary, parseSharedEntry, searchLibrary, similarTo, type SharedEntry } from './library';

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
          if (x.name === 'cardio of your choice') continue;
          expect(findInLibrary(x.name, BUILT_IN)?.metric, x.name).toBe(x.metric);
        }
      }
    }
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
});

describe('similarTo', () => {
  it('suggests swaps logged the same way that work the same main muscle', () => {
    const names = similarTo('bench press', BUILT_IN).map((e) => e.name);
    expect(names[0]).toBe('dumbbell bench press');
    expect(names).toContain('incline dumbbell press');
    expect(names).not.toContain('push-up'); // reps only
    expect(names).not.toContain('bench press');
    expect(similarTo('no such thing', BUILT_IN)).toEqual([]);
  });
});
