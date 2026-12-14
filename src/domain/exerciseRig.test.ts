import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { strFromU8, unzlibSync } from 'fflate';
import { expect, test } from 'vitest';
import rig from '../data/howtos/rig.json';
import clips from '../data/howtos/animations.json';

function media(file: string) {
  expect(file).toMatch(/^[a-z0-9-]+\.[\da-f]{16}\.(glb|track)$/);
  const data = readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url));
  expect(createHash('sha256').update(data).digest('hex').slice(0, 16)).toBe(file.split('.')[1]);
  return data;
}

function glb(file: string) {
  const data = media(file);
  expect(data.toString('ascii', 0, 4)).toBe('glTF');
  expect(data.readUInt32LE(8)).toBe(data.length);
  const doc = JSON.parse(data.toString('utf8', 20, 20 + data.readUInt32LE(12)));
  expect(doc.extensionsRequired).toEqual(['KHR_mesh_quantization']);
  expect(doc.buffers).toHaveLength(1);
  expect(doc.buffers[0].uri).toBeUndefined();
  return { doc, gzip: gzipSync(data).length };
}

test('shared geometry stays within the mobile budgets', () => {
  const { doc, gzip } = glb(rig.mannequin);
  expect(gzip).toBeLessThanOrEqual(150_000);
  const triangles = doc.accessors[doc.meshes[0].primitives[0].indices].count / 3;
  expect(triangles).toBeGreaterThanOrEqual(6000);
  expect(triangles).toBeLessThanOrEqual(10000);
  const props = new Set(Object.values(rig.demos).map((demo) => demo.prop));
  expect([...props].reduce((bytes, prop) => bytes + glb(prop).gzip, 0)).toBeLessThanOrEqual(90_000);
});

for (const [name, demo] of Object.entries(rig.demos)) {
  test(name + ' track matches the rig and how-to', () => {
    const data = media(demo.track);
    expect(data.length).toBeLessThanOrEqual(15_000);
    const motion = JSON.parse(strFromU8(unzlibSync(data)));
    expect(motion.version).toBe(1);
    expect(motion.durationMs).toEqual(clips.clips[name as keyof typeof clips.clips].durationMs);
    expect(motion.muscles).toEqual(name === 'bicep curl' ? ['biceps'] : ['glutes', 'hamstrings']);
    expect(motion.attachments).toHaveLength(name === 'bicep curl' ? 2 : 1);
    const { doc } = glb(rig.mannequin);
    const joints = doc.skins[0].joints.map((index: number) => doc.nodes[index].name);
    for (const { joint } of motion.attachments) expect(joints).toContain(joint);
    expect(motion.root).toHaveLength(72);
    for (const [joint, samples] of Object.entries<number[][]>(motion.rotations)) {
      expect(joints).toContain(joint);
      expect(samples).toHaveLength(motion.root.length);
      for (const q of samples) expect(Math.abs(Math.hypot(...q) - 32767)).toBeLessThan(1);
    }
  });
}
