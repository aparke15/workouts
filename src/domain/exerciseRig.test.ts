import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { strFromU8, unzlibSync } from 'fflate';
import { expect, test } from 'vitest';
import rig from '../data/howtos/rig.json';
import clips from '../data/howtos/animations.json';
import { BUILT_IN, libraryKey } from './library';

const mediaDir = new URL('../../public/exercise-media/', import.meta.url);
const catalog = new Map(BUILT_IN.map((entry) => [libraryKey(entry.name), entry]));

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
  expect(doc.buffers).toHaveLength(1);
  expect(doc.buffers[0].uri).toBeUndefined();
  return { doc, data };
}

test('every published GLB uses only mesh quantization, even outside the current manifest', () => {
  for (const file of readdirSync(mediaDir).filter((name) => name.endsWith('.glb'))) {
    const { doc } = glb(file);
    expect(doc.extensionsRequired, file).toEqual(['KHR_mesh_quantization']);
    expect(doc.extensionsUsed, file).toEqual(['KHR_mesh_quantization']);
  }
});

test('shared geometry stays within the mobile budgets', () => {
  const { doc, data } = glb(rig.mannequin);
  expect(data.length).toBe(rig.mannequinBytes);
  expect(gzipSync(data).length).toBeLessThanOrEqual(150_000);
  const triangles = doc.accessors[doc.meshes[0].primitives[0].indices].count / 3;
  expect(triangles).toBeGreaterThanOrEqual(6000);
  expect(triangles).toBeLessThanOrEqual(10000);
  const props = new Set(Object.values(rig.demos).map((demo) => demo.prop));
  expect([...props].reduce((bytes, prop) => bytes + gzipSync(glb(prop).data).length, 0)).toBeLessThanOrEqual(90_000);
});

test('projected catalog assets leave at least half the 12 MB cache free', () => {
  const demos = Object.values(rig.demos);
  expect(demos.length).toBeGreaterThan(0);
  const props = new Map(demos.map(({ prop, propBytes }) => [prop, propBytes]));
  const propBytes = [...props.values()].reduce((sum, bytes) => sum + bytes, 0);
  const averageTrack = demos.reduce((sum, demo) => sum + demo.trackBytes, 0) / demos.length;
  // Cache Storage holds decoded responses. Count each shared asset once, then one track per built-in.
  const projected = rig.mannequinBytes + propBytes + BUILT_IN.length * averageTrack;
  expect(projected).toBeLessThan(12_000_000 / 2);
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

const pilotAttachments: Record<string, number> = { 'bicep curl': 2, 'romanian deadlift': 1 };

for (const [name, demo] of Object.entries(rig.demos)) {
  test(name + ' track matches the rig and how-to', () => {
    const entry = catalog.get(name);
    expect.assert(entry, `not a canonical built-in key: ${name}`);
    const data = media(demo.track);
    expect(data.length).toBe(demo.trackBytes);
    expect(media(demo.prop).length).toBe(demo.propBytes);
    expect(data.length).toBeLessThanOrEqual(15_000);
    const motion = JSON.parse(strFromU8(unzlibSync(data)));
    expect(motion.version).toBe(1);
    expect(motion.durationMs).toBeGreaterThan(0);
    if (Object.hasOwn(clips.clips, name)) {
      expect(motion.durationMs).toBe(clips.clips[name as keyof typeof clips.clips].durationMs);
    }
    expect(Array.isArray(motion.muscles)).toBe(true);
    expect(motion.muscles.length).toBeGreaterThan(0);
    for (const muscle of motion.muscles) expect(entry.muscles).toContain(muscle);
    expect(motion.root.length).toBeGreaterThan(0);
    const count = pilotAttachments[name];
    if (count !== undefined) {
      expect(motion.attachments).toHaveLength(count);
      expect(motion.root).toHaveLength(72);
    }
    const { doc } = glb(rig.mannequin);
    const joints = doc.skins[0].joints.map((index: number) => doc.nodes[index].name);
    for (const { joint } of motion.attachments) expect(joints).toContain(joint);
    for (const [joint, samples] of Object.entries<number[][]>(motion.rotations)) {
      expect(joints).toContain(joint);
      expect(samples).toHaveLength(motion.root.length);
      for (const q of samples) expect(Math.abs(Math.hypot(...q) - 32767)).toBeLessThan(1);
    }
  });
}
