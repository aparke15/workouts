import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { strFromU8, unzlibSync } from 'fflate';
import { expect, test } from 'vitest';
import manifest from '../data/howtos/rig.json';
import clips from '../data/howtos/animations.json';
import { SHAPES } from '../ui/bodyPaths';
import { BUILT_IN, findInLibrary, groupsOf, libraryKey } from './library';

interface Demo { variant?: string; props: string[]; track: string; trackBytes: number }
interface Motion {
  version: number;
  durationMs: number;
  loop?: boolean;
  view: number[];
  muscles: string[];
  attachments: { prop: string; joint?: string; offset: number[]; rotation?: number[] }[];
  root: number[][];
  rotations: Record<string, number[][]>;
}
const mediaDir = new URL('../../public/exercise-media/', import.meta.url);
const catalog = new Map(BUILT_IN.map((entry) => [libraryKey(entry.name), entry]));
const rig = manifest as { mannequin: string; mannequinBytes: number; props: Record<string, { file: string; bytes: number }>; demos: Record<string, Demo> };
const videos = clips.clips as Record<string, { variant?: string; durationMs: number }>;
const CACHE_CEILING = 12 * 1024 * 1024;

function media(file: string) {
  expect(file).toMatch(/^[a-z0-9-]+\.[\da-f]{16}\.(glb|track)$/);
  const data = readFileSync(new URL(file, mediaDir));
  expect(createHash('sha256').update(data).digest('hex').slice(0, 16)).toBe(file.split('.')[1]);
  return data;
}

function glb(file: string) {
  const data = media(file);
  expect(data.toString('ascii', 0, 4)).toBe('glTF');
  expect(data.readUInt32LE(8)).toBe(data.length);
  const doc = JSON.parse(data.toString('utf8', 20, 20 + data.readUInt32LE(12)));
  expect(doc.extensionsRequired).toEqual(['KHR_mesh_quantization']);
  expect(doc.extensionsUsed).toEqual(['KHR_mesh_quantization']);
  expect(doc.buffers).toHaveLength(1);
  expect(doc.buffers[0].uri).toBeUndefined();
  expect(doc.images).toBeUndefined();
  return { doc, data, gzip: gzipSync(data).length };
}

test('every published GLB uses only mesh quantization, even outside the current manifest', () => {
  for (const file of readdirSync(mediaDir).filter((name) => name.endsWith('.glb'))) {
    const { doc } = glb(file);
    expect(doc.extensionsRequired, file).toEqual(['KHR_mesh_quantization']);
    expect(doc.extensionsUsed, file).toEqual(['KHR_mesh_quantization']);
  }
});

function motion(demo: Demo): Motion {
  return JSON.parse(strFromU8(unzlibSync(media(demo.track))));
}

const { doc: body } = glb(rig.mannequin);
const joints: string[] = body.skins[0].joints.map((index: number) => body.nodes[index].name);
const drawn = new Set<string>(SHAPES.map((shape) => shape.muscle));

test('conditioning shows only drawable catalog regions, including supporting muscles', () => {
  for (const name of ['jumping jacks', 'high knees', 'treadmill', 'stationary bike', 'elliptical']) {
    expect(catalog.get(name)?.muscles, name).toEqual(['cardio']);
    expect(motion(rig.demos[name]!).muscles, name).toEqual([]);
  }
  expect(motion(rig.demos['jump rope']!).muscles).toEqual(['calves']);
  expect(motion(rig.demos['rowing machine']!).muscles).toEqual(['upper back']);
  expect(motion(rig.demos['stair climber']!).muscles).toEqual(['glutes']);
});

test('shared geometry stays within the mobile budgets', () => {
  const { doc, data } = glb(rig.mannequin);
  expect(data.length).toBe(rig.mannequinBytes);
  expect(gzipSync(data).length).toBeLessThanOrEqual(150_000);
  const triangles = doc.accessors[doc.meshes[0].primitives[0].indices].count / 3;
  expect(triangles).toBeGreaterThanOrEqual(6000);
  expect(triangles).toBeLessThanOrEqual(10000);
  let total = 0;
  for (const { file, bytes } of Object.values(rig.props)) {
    const prop = glb(file);
    expect(prop.data.length).toBe(bytes);
    expect(prop.doc.skins).toBeUndefined();
    total += prop.gzip;
  }
  expect(total).toBeLessThanOrEqual(90_000);
});

test('shared rig matches the dual quaternion shader inputs', () => {
  const { doc, data } = glb(rig.mannequin);
  const start = 28 + data.readUInt32LE(12);
  const weights = doc.accessors[doc.meshes[0].primitives[0].attributes.WEIGHTS_0];
  expect(weights).toMatchObject({ type: 'VEC4', componentType: 5121, normalized: true });
  const offset = start + doc.bufferViews[weights.bufferView].byteOffset;
  for (let i = offset; i < offset + 4 * weights.count; i += 4) {
    const a = data[i]!, b = data[i + 1]!;
    if (a < b || a + b !== 255 || data.readUInt16LE(i + 2) !== 0) {
      throw new Error('Expected one or two ordered influences at vertex ' + (i - offset) / 4);
    }
  }
  // The shader strips a uniform 2x scale before extracting each rotation.
  const binds = doc.accessors[doc.skins[0].inverseBindMatrices];
  const base = start + doc.bufferViews[binds.bufferView].byteOffset;
  for (let i = 0; i < binds.count; i++) {
    const columns = Array.from({ length: 12 }, (_, j) => data.readFloatLE(base + i * 64 + j * 4));
    expect(columns).toEqual([2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0]);
  }
});

test('demo keys are canonical built-ins, every prop is used and the catalog fits the cache', () => {
  const used = new Set<string>();
  const demos = Object.values(rig.demos);
  expect(demos.length).toBeGreaterThan(0);
  for (const [key, demo] of Object.entries(rig.demos)) {
    expect(catalog.has(key), key).toBe(true);
    // Aliases and stray spacing resolve to the same canonical demo.
    expect(libraryKey(findInLibrary(key.toUpperCase(), BUILT_IN)!.name)).toBe(key);
    for (const prop of demo.props) {
      expect(Object.hasOwn(rig.props, prop), prop).toBe(true);
      used.add(prop);
    }
    expect(new Set(demo.props).size).toBe(demo.props.length);
  }
  expect([...used].sort()).toEqual(Object.keys(rig.props).sort());
  // Cache Storage holds decoded responses: shared assets once, plus one track per built-in.
  const shared = rig.mannequinBytes + Object.values(rig.props).reduce((sum, prop) => sum + prop.bytes, 0);
  const averageTrack = demos.reduce((sum, demo) => sum + demo.trackBytes, 0) / demos.length;
  expect(shared + BUILT_IN.length * averageTrack).toBeLessThan(CACHE_CEILING / 2);
  const largest = Math.max(...demos.map((demo) => demo.trackBytes));
  expect(shared + BUILT_IN.length * largest).toBeLessThanOrEqual(CACHE_CEILING);
});

for (const [name, demo] of Object.entries(rig.demos)) {
  test(name + ' track matches the rig and how-to', () => {
    const entry = catalog.get(name);
    expect.assert(entry, `not a canonical built-in key: ${name}`);
    const data = media(demo.track);
    expect(data.length).toBe(demo.trackBytes);
    expect(data.length).toBeLessThanOrEqual(15_000);
    const track = motion(demo);
    expect(track.version).toBe(2);
    const samples = track.root.length;
    expect(samples).toBeGreaterThanOrEqual(2);
    const loop = track.loop !== false;
    if (!loop) expect(track.loop).toBe(false);
    expect(track.durationMs).toBe((loop ? samples : samples - 1) * 50);
    // A clip and a track for the same key show the same movement and equipment.
    const clip = videos[name];
    if (clip) {
      expect(track.durationMs).toBe(clip.durationMs);
      expect(demo.variant).toBe(clip.variant);
    }
    // Highlights come from the how-to's own muscles and are drawn on the body map.
    if (entry.muscles.flatMap(groupsOf).some((muscle) => drawn.has(muscle))) expect(track.muscles.length).toBeGreaterThan(0);
    else expect(track.muscles).toEqual([]);
    expect(track.muscles).toEqual([...track.muscles].sort());
    for (const muscle of track.muscles) {
      expect(entry.muscles).toContain(muscle);
      expect(drawn.has(muscle), muscle).toBe(true);
    }
    expect(track.view).toHaveLength(4);
    expect(track.view[3]).toBeGreaterThanOrEqual(1.1);
    const placed = new Set<string>();
    for (const { prop, joint, offset, rotation } of track.attachments) {
      expect(demo.props).toContain(prop);
      placed.add(prop);
      if (joint !== undefined) expect(joints).toContain(joint);
      expect(offset).toHaveLength(3);
      if (rotation) {
        expect(rotation).toHaveLength(4);
        expect(Math.abs(Math.hypot(...rotation) - 1)).toBeLessThan(1e-5);
      }
    }
    expect([...placed].sort()).toEqual([...demo.props].sort());
    expect(track.root.every((p) => p.length === 3 && p.every(Number.isInteger))).toBe(true);
    for (const [joint, values] of Object.entries(track.rotations)) {
      expect(joints).toContain(joint);
      expect(values).toHaveLength(samples);
      for (const q of values) expect(Math.abs(Math.hypot(...q) - 32767)).toBeLessThan(1);
      // Neighbouring samples share a hemisphere, so readers can blend them linearly.
      for (let i = 1; i < samples; i++) {
        expect(values[i]!.reduce((dot, v, j) => dot + v * values[i - 1]![j]!, 0)).toBeGreaterThan(0);
      }
    }
  });
}
