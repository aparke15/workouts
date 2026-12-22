import { createHash } from 'node:crypto';
import { existsSync, readFileSync, statSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import rig from '../data/howtos/rig.json';
import {
  ANIMATION_FORMAT,
  clipForEntry,
  clipForName,
  clipLabel,
  clipUrl,
  demoForEntry,
  demoForName,
  parseAnimationManifest,
  parseExerciseClip,
  playButtonLabel,
  stillPosition,
  type AnimationManifest,
} from './exerciseAnimation';
import { BUILT_IN, libraryKey, type SharedEntry } from './library';

const manifestUrl = new URL('../data/howtos/animations.json', import.meta.url);
const mediaDir = new URL('../../public/exercise-media/', import.meta.url);
const rawManifest = JSON.parse(readFileSync(manifestUrl, 'utf8')) as AnimationManifest;
const clips = parseAnimationManifest(rawManifest);

const builtInKeys = new Set(BUILT_IN.map((e) => libraryKey(e.name)));
const aliasKeys = new Set(BUILT_IN.flatMap((e) => (e.aliases ?? []).map(libraryKey)));

describe('exerciseAnimation domain', () => {
  it('validates clip metadata and rejects unsafe filenames or bad values', () => {
    expect(
      parseExerciseClip({ file: 'bicep-curl.0123456789abcdef.mp4', variant: ' dumbbells ', bytes: 70000, durationMs: 3600 }),
    ).toEqual({
      file: 'bicep-curl.0123456789abcdef.mp4',
      variant: 'dumbbells',
      bytes: 70000,
      durationMs: 3600,
    });
    expect(parseExerciseClip({ file: '../evil.0123456789abcdef.mp4', bytes: 1000, durationMs: 1000 })).toBeUndefined();
    expect(parseExerciseClip({ file: 'https://evil.com/a.mp4', bytes: 1000, durationMs: 1000 })).toBeUndefined();
    expect(parseExerciseClip({ file: 'no-hash.mp4', bytes: 1000, durationMs: 1000 })).toBeUndefined();
    expect(parseExerciseClip({ file: 'bicep-curl.0123456789abcdef.mp4', bytes: 0, durationMs: 1000 })).toBeUndefined();
    expect(parseExerciseClip({ file: 'bicep-curl.0123456789abcdef.mp4', bytes: 1000, durationMs: 0 })).toBeUndefined();
    expect(parseExerciseClip({ file: 'bicep-curl.0123456789abcdef.mp4', variant: 'bad\nline', bytes: 1000, durationMs: 1000 })).toBeUndefined();
    const hold = { file: 'dead-hang.0123456789abcdef.mp4', bytes: 40000, durationMs: 4500, loop: false };
    expect(parseExerciseClip(hold)).toEqual(hold);
    expect(parseExerciseClip({ ...hold, loop: 'false' })).toBeUndefined();
    expect(parseExerciseClip({ ...hold, preview: 0.4 })).toEqual({ ...hold, preview: 0.4 });
    for (const preview of [0, 1, -0.2, NaN, '0.4', null]) expect(parseExerciseClip({ ...hold, preview })).toBeUndefined();
    // A loop always previews a quarter of the way through.
    expect(parseExerciseClip({ ...hold, loop: undefined, preview: 0.4 })).toBeUndefined();
  });

  it('picks the still pose from the playback policy', () => {
    expect(stillPosition({})).toBe(0.25);
    expect(stillPosition({ loop: true })).toBe(0.25);
    expect(stillPosition({ loop: false })).toBe(1);
    expect(stillPosition({ loop: false, preview: 0.4 })).toBe(0.4);
  });

  it('resolves names and aliases without falling back to a related exercise, free text or a shared entry', () => {
    expect(clipForName('bicep curl', clips)?.entry.name).toBe('bicep curl');
    expect(clipForName('dumbbell curl', clips)?.entry.name).toBe('bicep curl');
    const rdl = clipForName('  RDL  ', clips);
    const stiff = clipForName('stiff leg deadlift', clips);
    expect(rdl?.entry.name).toBe('romanian deadlift');
    expect(stiff?.entry.name).toBe('stiff leg deadlift');
    expect(stiff?.clip.file).not.toBe(rdl?.clip.file);
    expect(clipForName('stiff leg deadlift', { 'romanian deadlift': rdl!.clip })).toBeUndefined();
    expect(clipForName('RDL', { 'stiff leg deadlift': stiff!.clip })).toBeUndefined();
    expect(clipForName('curl', clips)).toBeUndefined();
    expect(clipForName('custom mystery lift', clips)).toBeUndefined();
    expect(clipForName('toString', clips)).toBeUndefined();

    // Shared library entries are always rejected even if they share a name.
    const shared: SharedEntry = {
      id: 's1',
      name: 'bicep curl',
      metric: 'weight_reps',
      muscles: ['biceps'],
      equipment: ['dumbbell'],
      status: 'approved',
      mine: false,
    };
    expect(clipForEntry(shared, clips)).toBeUndefined();
  });

  it('formats URLs and accessible labels cleanly', () => {
    const curl = clips['bicep curl']!;
    expect(clipUrl(curl)).toBe(`/exercise-media/${curl.file}`);
    expect(playButtonLabel(curl)).toBe('play demo · dumbbells');
    expect(clipLabel('bicep curl', curl)).toBe('bicep curl (dumbbells) demo');
    expect(playButtonLabel()).toBe('play demo');
    expect(clipLabel('bicep curl')).toBe('bicep curl demo');
    expect(() => clipUrl({ file: '../escape.mp4', bytes: 1, durationMs: 1000 })).toThrow(/unsafe clip file/);
  });
});

describe('published 3D demos', () => {
  for (const [key, demo] of Object.entries(rig.demos)) {
    it(`resolves only the built-in name and aliases for ${key}`, () => {
      const entry = BUILT_IN.find((item) => libraryKey(item.name) === key);
      expect.assert(entry);
      expect(demoForEntry(entry, rig.demos)).toBe(demo);
      for (const name of [key, ...(entry.aliases ?? [])]) {
        expect(demoForName(`  ${name.toUpperCase()}  `, rig.demos)?.demo, name).toBe(demo);
      }
      // A related name may have a demo of its own. It must never select this one.
      const onlyThisDemo = { [key]: demo };
      for (const name of [...(entry.related ?? []), 'custom mystery lift', 'toString']) {
        expect(demoForName(name, onlyThisDemo), name).toBeUndefined();
      }
      const shared: SharedEntry = { ...entry, id: 's1', status: 'approved', mine: false };
      expect(demoForEntry(shared, rig.demos)).toBeUndefined();
      expect(demoForEntry(entry, Object.create(onlyThisDemo))).toBeUndefined();
    });
  }
});

describe('published animations.json manifest', () => {
  it('uses canonical built-in keys and every file exists on disk with matching hash and bytes', () => {
    expect(rawManifest.format).toBe(ANIMATION_FORMAT);
    const keys = Object.keys(rawManifest.clips);
    expect(keys.sort()).toEqual([...builtInKeys].sort());
    const content = new Set<string>();
    for (const key of keys) {
      expect(builtInKeys.has(key), `orphan key: ${key}`).toBe(true);
      expect(aliasKeys.has(key), `alias key: ${key}`).toBe(false);
      const clip = parseExerciseClip(rawManifest.clips[key]);
      expect(clip, `invalid clip for ${key}`).toBeDefined();
      const fileUrl = new URL(clip!.file, mediaDir);
      expect(existsSync(fileUrl), `missing media file: ${clip!.file}`).toBe(true);
      const bytes = readFileSync(fileUrl);
      expect(statSync(fileUrl).size, `byte mismatch for ${clip!.file}`).toBe(clip!.bytes);
      const hashPrefix = createHash('sha256').update(bytes).digest('hex').slice(0, 16);
      const expectedHash = clip!.file.split('.')[1];
      expect(expectedHash, `hash mismatch for ${clip!.file}`).toBe(hashPrefix);
      expect(content.has(hashPrefix), `duplicate video for ${key}`).toBe(false);
      content.add(hashPrefix);
    }
  });
});
