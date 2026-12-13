import { describe, expect, it } from 'vitest';
import { LIMITS } from './checks';
import { HOWTO_LIMITS, cuesAsNotes, demoUrl, emptyHowToDraft, howToKey, howToToDraft, parseHowTo, parseHowToDraft, serializeHowTos, type HowTo } from './howto';
import { BUILT_IN } from './library';

const example: HowTo = {
  setup: ['hold a dumbbell or kettlebell upright against your chest, elbows under it', 'feet a little wider than hips, toes turned out slightly'],
  steps: ['sit down between your heels, keeping the weight against your chest', 'go as low as you can with your chest up', 'stand up by pushing the floor away'],
  cues: ['elbows inside the knees at the bottom', 'whole foot on the floor', 'chest tall'],
  mistakes: ['heels lifting: widen the stance or squat less deep', 'knees caving in on the way up: push them out over the toes'],
};

describe('parseHowTo', () => {
  it('accepts a valid how-to and trims lines', () => {
    expect(parseHowTo(example)).toEqual(example);
    expect(parseHowTo({ steps: ['  step one  '], cues: ['  cue one  '] })).toEqual({
      setup: [],
      steps: ['step one'],
      cues: ['cue one'],
      mistakes: [],
    });
  });

  it('rejects empty objects and non-objects', () => {
    expect(parseHowTo(null)).toBeUndefined();
    expect(parseHowTo('text')).toBeUndefined();
    expect(parseHowTo([])).toBeUndefined();
    expect(parseHowTo({})).toBeUndefined();
    expect(parseHowTo({ setup: [], steps: [], cues: [], mistakes: [] })).toBeUndefined();
  });

  it('rejects too many lines in any section', () => {
    expect(parseHowTo({ ...example, setup: ['a', 'b', 'c', 'd'] })).toBeUndefined();
    expect(parseHowTo({ ...example, steps: ['1', '2', '3', '4', '5', '6'] })).toBeUndefined();
    expect(parseHowTo({ ...example, cues: ['1', '2', '3', '4', '5'] })).toBeUndefined();
    expect(parseHowTo({ ...example, mistakes: ['1', '2', '3', '4'] })).toBeUndefined();
  });

  it('rejects lines over 120 characters, blank lines, and non-strings', () => {
    expect(parseHowTo({ steps: ['a'.repeat(HOWTO_LIMITS.line)] })).toBeDefined();
    expect(parseHowTo({ steps: ['a'.repeat(HOWTO_LIMITS.line + 1)] })).toBeUndefined();
    expect(parseHowTo({ steps: ['   '] })).toBeUndefined();
    expect(parseHowTo({ steps: [123] })).toBeUndefined();
    expect(parseHowTo({ steps: 'not an array' })).toBeUndefined();
  });

  it('rejects total text over 1,200 characters', () => {
    const line120 = 'a'.repeat(120);
    // 10 lines × 120 = 1,200 (ok); add 1 more char = 1,201 (rejected).
    const atLimit = {
      setup: [line120, line120, line120],
      steps: [line120, line120, line120, line120, line120],
      cues: [line120, line120],
      mistakes: [],
    };
    expect(parseHowTo(atLimit)).toBeDefined();
    expect(parseHowTo({ ...atLimit, mistakes: ['x'] })).toBeUndefined();
  });

  it('rejects control characters and URLs', () => {
    expect(parseHowTo({ steps: ['line one\nline two'] })).toBeUndefined();
    expect(parseHowTo({ steps: ['tab\there'] })).toBeUndefined();
    expect(parseHowTo({ steps: ['see http://example.com'] })).toBeUndefined();
    expect(parseHowTo({ steps: ['see https://example.com'] })).toBeUndefined();
    expect(parseHowTo({ steps: ['visit www.example.com'] })).toBeUndefined();
    expect(parseHowTo({ steps: ['visit WWW.EXAMPLE.COM'] })).toBeUndefined();
  });
});

describe('howToKey', () => {
  it('resolves exact names and aliases with case/spacing normalized, but not related or free text', () => {
    expect(howToKey('goblet squat', BUILT_IN)).toBe('goblet squat');
    expect(howToKey('  RDL  ', BUILT_IN)).toBe('romanian deadlift');
    expect(howToKey('OHP', BUILT_IN)).toBe('overhead press');
    expect(howToKey('Barbell  Back  Squat', BUILT_IN)).toBe('back squat');
    // Related names are separate exercises and must not inherit another entry's how-to.
    expect(howToKey('seated calf raise', BUILT_IN)).not.toBe('calf raise');
    expect(howToKey('mystery custom lift', BUILT_IN)).toBeUndefined();
    expect(howToKey('   ', BUILT_IN)).toBeUndefined();
  });
});

describe('cuesAsNotes', () => {
  it('joins cues with newlines and stays within exerciseNote limit', () => {
    const notes = cuesAsNotes(example);
    expect(notes).toBe('elbows inside the knees at the bottom\nwhole foot on the floor\nchest tall');
    expect(notes.length).toBeLessThanOrEqual(LIMITS.exerciseNote);
  });
});

describe('demoUrl', () => {
  it('builds a fixed search URL encoding the catalog name', () => {
    const url = demoUrl('pull-up & dip');
    expect(url).toMatch(/^https:\/\/www\.youtube\.com\/results\?search_query=/);
    expect(url).toContain(encodeURIComponent('pull-up & dip exercise form'));
  });
});

describe('serializeHowTos', () => {
  it('sorts keys alphabetically and writes one entry per line', () => {
    const out = serializeHowTos({
      'b lift': { setup: ['a'], steps: ['b'], cues: ['c'], mistakes: ['d'] },
      'a lift': { setup: ['a'], steps: ['b'], cues: ['c'], mistakes: ['d'] },
    });
    expect(out.indexOf('"a lift"')).toBeLessThan(out.indexOf('"b lift"'));
    expect(JSON.parse(out)).toMatchObject({ format: 'workout-guy/howtos@1' });
  });
});

describe('parseHowToDraft', () => {
  it('returns undefined for blank drafts, parses lines cleanly, and reports errors', () => {
    expect(parseHowToDraft(emptyHowToDraft())).toEqual({ total: 0 });
    expect(parseHowToDraft(howToToDraft(example)).howto).toEqual(example);
    expect(parseHowToDraft({ ...emptyHowToDraft(), steps: 'step one\n\n  step two  ' }).howto).toEqual({
      setup: [],
      steps: ['step one', 'step two'],
      cues: [],
      mistakes: [],
    });
    expect(parseHowToDraft({ ...emptyHowToDraft(), cues: '1\n2\n3\n4\n5' }).error).toMatch(/at most 4/);
    expect(parseHowToDraft({ ...emptyHowToDraft(), steps: 'see https://example.com' }).error).toMatch(/no links/);
    expect(parseHowToDraft({ ...emptyHowToDraft(), steps: 'a'.repeat(121) }).error).toMatch(/120/);
  });
});
