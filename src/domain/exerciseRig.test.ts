import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { strFromU8, unzlibSync } from 'fflate';
import { Quaternion, Vector3, type SkinnedMesh } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { expect, test } from 'vitest';
import manifest from '../data/howtos/rig.json';
import clips from '../data/howtos/animations.json';
import { SHAPES } from '../ui/bodyPaths';
import type { Fixture } from '../ui/exerciseFixtures';
import { BUILT_IN, findInLibrary, groupsOf, libraryKey } from './library';

interface Demo { variant?: string; props: string[]; track: string; trackBytes: number }
interface Motion {
  version: number;
  durationMs: number;
  loop?: boolean;
  view: number[];
  elevation?: number;
  azimuth?: number;
  muscles: string[];
  workingSide?: -1 | 1;
  openHands?: (-1 | 1)[];
  openSpans?: [side: number, from: number, to: number][];
  focus?: string;
  bilateral?: string[];
  attachments: { prop: string; joint?: string; offset: number[]; rotation?: number[]; swivel?: number[][] }[];
  fixtures?: Fixture[];
  root: number[][];
  rotations: Record<string, number[][]>;
}
const mediaDir = new URL('../../public/exercise-media/', import.meta.url);
const catalog = new Map(BUILT_IN.map((entry) => [libraryKey(entry.name), entry]));
const rig = manifest as { mannequin: string; mannequinBytes: number; props: Record<string, { file: string; bytes: number }>; demos: Record<string, Demo> };
const videos = clips.clips as Record<string, { variant?: string; durationMs: number; loop?: false }>;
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

test('each muscle on the body map is highlighted by at least one demo', () => {
  const highlighted = new Set(Object.values(rig.demos).flatMap(demo => motion(demo).muscles));
  expect(highlighted).toEqual(drawn);
});

test('single-side demonstrations highlight the loaded side of the rest mesh', () => {
  for (const key of ['single-arm hammer curl', 'dumbbell row'] as const) {
    const track = motion(rig.demos[key]!);
    expect(track.workingSide).toBe(1);
    expect(track.attachments.find(p => p.prop === 'dumbbell')?.joint).toBe('hand' + track.workingSide);
  }
  for (const key of ['step-up', 'bulgarian split squat']) expect(motion(rig.demos[key]!).workingSide).toBe(-1);
  for (const key of ['hammer curl', 'dumbbell shrug', 'barbell row']) expect(motion(rig.demos[key]!).workingSide).toBeUndefined();
});

test('toe raises use the anterior shin and heel raises use the calf contours', () => {
  expect(motion(rig.demos['kettlebell tibialis raise']!).focus).toBe('tibialis anterior');
  expect(motion(rig.demos['seated calf raise']!).focus).toBeUndefined();
  expect(motion(rig.demos['standing calf raise']!).muscles).toEqual(['calves']);
});

test('conditioning shows only drawable catalog regions, including supporting muscles', () => {
  for (const name of ['jumping jacks', 'high knees', 'stationary bike']) {
    expect(catalog.get(name)?.muscles, name).toEqual(['cardio']);
    expect(motion(rig.demos[name]!).muscles, name).toEqual([]);
  }
  expect(motion(rig.demos['jump rope']!).muscles).toEqual(['calves']);
  expect(motion(rig.demos['rowing machine']!).muscles).toEqual(['upper back']);
  expect(motion(rig.demos['stair climber']!).muscles).toEqual(['glutes']);
  expect(motion(rig.demos['treadmill']!).muscles).toEqual(['calves']);
  expect(motion(rig.demos['elliptical']!).muscles).toEqual(['glutes']);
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
  const indices = doc.accessors[doc.meshes[0].primitives[0].attributes.JOINTS_0];
  expect(indices).toMatchObject({ type: 'VEC4', componentType: 5121, count: weights.count });
  const palette = start + doc.bufferViews[indices.bufferView].byteOffset;
  for (let i = offset; i < offset + 4 * weights.count; i += 4) {
    const j = palette + i - offset;
    if (data[j]! >= joints.length || data[j + 1]! >= joints.length) {
      throw new Error('Joint outside the shader palette at vertex ' + (i - offset) / 4);
    }
    const a = data[i]!, b = data[i + 1]!;
    if (a < b || a + b !== 255 || data.readUInt16LE(i + 2) !== 0) {
      throw new Error('Expected one or two ordered influences at vertex ' + (i - offset) / 4);
    }
  }
  // The shader strips a uniform 2x scale before extracting each rotation.
  const binds = doc.accessors[doc.skins[0].inverseBindMatrices];
  expect(binds.count).toBe(joints.length);
  const base = start + doc.bufferViews[binds.bufferView].byteOffset;
  for (let i = 0; i < binds.count; i++) {
    const columns = Array.from({ length: 12 }, (_, j) => data.readFloatLE(base + i * 64 + j * 4));
    expect(columns).toEqual([2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0]);
  }
});

test('lat pulldown leans from seated hips and draws both shoulder blades down and in', async () => {
  const { scene } = await new GLTFLoader().parseAsync(new Uint8Array(media(rig.mannequin)).buffer, '');
  const mesh = scene.getObjectByName('Athlete') as SkinnedMesh;
  const bone = (name: string) => mesh.skeleton.getBoneByName(name)!;
  const world = (name: string) => bone(name).getWorldPosition(new Vector3());
  const rest = bone('pelvis').position.clone();
  const track = motion(manifest.demos['lat pulldown']);
  const bar = track.attachments.find((item) => item.prop === 'lat-bar')!;
  const carrier = bone(bar.joint!);
  const barRotation = bar.rotation ? new Quaternion().fromArray(bar.rotation).normalize() : new Quaternion();
  // Probe actual rear skin inside the arm seams. On single-influence vertices
  // Three's bone transform and the viewer's dual quaternion are identical.
  const position = mesh.geometry.getAttribute('position');
  const weights = mesh.geometry.getAttribute('skinWeight');
  const blades = [-1, 1].map((side) => {
    const vertices: number[] = [];
    for (let i = 0; i < position.count; i++) {
      const p = new Vector3().fromBufferAttribute(position, i).multiplyScalar(2);
      if (side * p.x > 0.10 && side * p.x < 0.16 && p.y > 1.35 && p.y < 1.48 && p.z < -0.07
          && weights.getX(i) === 1) vertices.push(i);
    }
    expect(vertices.length).toBeGreaterThanOrEqual(5);
    return () => {
      const sum = new Vector3();
      for (const i of vertices) sum.add(mesh.getVertexPosition(i, new Vector3()));
      return bone('spine').worldToLocal(sum.divideScalar(vertices.length));
    };
  });
  const poses = track.root.map((root, i) => {
    bone('pelvis').position.fromArray(root).multiplyScalar(0.0001).add(rest);
    for (const [name, samples] of Object.entries(track.rotations)) {
      bone(name).quaternion.fromArray(samples[i]!).normalize();
    }
    scene.updateMatrixWorld();
    const hips = world('thigh1').lerp(world('thigh-1'), 0.5);
    const torso = world('head').sub(hips);
    const lean = Math.atan2(-torso.z, torso.y) * 180 / Math.PI;
    const center = carrier.localToWorld(new Vector3().fromArray(bar.offset));
    const cable = carrier.getWorldQuaternion(new Quaternion()).multiply(barRotation);
    expect(cable.angleTo(new Quaternion())).toBeLessThan(0.002);
    for (const side of [-1, 1]) {
      // Rest grip centres from pose.py, in glTF axes.
      const grip = bone('hand' + side).localToWorld(new Vector3(side * 0.006, -0.085, 0.003));
      expect(Math.hypot(grip.y - center.y, grip.z - center.z)).toBeLessThan(0.002);
      expect(side * (grip.x - center.x)).toBeCloseTo(0.355, 2);
    }
    return { hips, lean, center, feet: [world('foot1'), world('foot-1')], back: blades.map((sample) => sample()) };
  });
  const top = poses[0]!;
  const peak = poses.reduce((a, b) => a.center.y < b.center.y ? a : b);
  expect(track.loop).not.toBe(false);
  expect(top.lean).toBeGreaterThan(0);
  expect(peak.lean - top.lean).toBeGreaterThan(5);
  expect(peak.lean).toBeLessThan(18);
  expect(top.center.y - peak.center.y).toBeGreaterThan(0.6);
  for (const [i, p] of top.back.entries()) {
    expect(Math.abs(p.x) - Math.abs(peak.back[i]!.x)).toBeGreaterThan(0.025);
    expect(p.y - peak.back[i]!.y).toBeGreaterThan(0.025);
  }
  for (const [i, pose] of poses.entries()) {
    const next = poses[(i + 1) % poses.length]!;
    expect(pose.hips.distanceTo(top.hips)).toBeLessThan(0.001);
    for (const [j, foot] of pose.feet.entries()) expect(foot.distanceTo(top.feet[j]!)).toBeLessThan(0.001);
    expect(Math.abs(pose.lean - next.lean)).toBeLessThan(1);
    expect(pose.center.distanceTo(next.center)).toBeLessThan(0.055);
    expect(Math.hypot(pose.center.x - top.center.x, pose.center.z - top.center.z)).toBeLessThan(0.002);
    for (const [j, p] of pose.back.entries()) expect(p.distanceTo(next.back[j]!)).toBeLessThan(0.006);
  }
});

test('every built-in has its own 3D track under its canonical key', () => {
  expect(Object.keys(rig.demos).sort()).toEqual([...catalog.keys()].sort());
  const tracks = Object.values(rig.demos).map(({ track }) => track.split('.')[1]);
  expect(new Set(tracks).size).toBe(catalog.size);
});

test('demo keys are canonical built-ins, every prop is used and the catalog fits the cache', () => {
  const used = new Set<string>();
  const demos = Object.values(rig.demos);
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

// The tracks hold about a million numbers between them, and an expect() costs far more than the
// arithmetic it checks. These return what is wrong with a channel, if anything, so each channel
// needs a single expect().
const unitLength = (q: number[]) => Math.abs(Math.hypot(...q) - 32767) < 1;
/** Neighbouring samples share a hemisphere, so readers can blend them linearly. */
const sameHemisphere = (p: number[], q: number[]) => q.reduce((dot, v, i) => dot + v * p[i]!, 0) > 0;
function channelFault(values: number[][], samples: number): string | undefined {
  if (values.length !== samples) return `${values.length} samples instead of ${samples}`;
  for (const [i, q] of values.entries()) {
    if (q.length !== 4) return `sample ${i} has ${q.length} components`;
    if (!unitLength(q)) return `sample ${i} is not a unit quaternion: ${q}`;
    if (i && !sameHemisphere(values[i - 1]!, q)) return `samples ${i - 1} and ${i} are in opposite hemispheres`;
  }
}

test('a broken rotation channel is reported', () => {
  const q = [0, 0, 0, 32767], flipped = [0, 0, 0, -32767];
  expect(channelFault([q, q], 2)).toBeUndefined();
  expect(channelFault([q], 2)).toBe('1 samples instead of 2');
  expect(channelFault([q, [0, 0, 32767]], 2)).toBe('sample 1 has 3 components');
  expect(channelFault([q, [0, 0, 0, 32760]], 2)).toContain('sample 1 is not a unit quaternion');
  expect(channelFault([q, [0, 0, 0, NaN]], 2)).toContain('sample 1 is not a unit quaternion');
  expect(channelFault([q, flipped], 2)).toBe('samples 0 and 1 are in opposite hemispheres');
});

for (const [name, demo] of Object.entries(rig.demos)) {
  test(name + ' track matches the rig and how-to', () => {
    const entry = catalog.get(name);
    expect.assert(entry, `not a canonical built-in key: ${name}`);
    const data = media(demo.track);
    expect(data.length).toBe(demo.trackBytes);
    expect(data.length).toBeLessThanOrEqual(15_000);
    const track = motion(demo);
    expect(track.version).toBe(track.openSpans ? 4 : track.fixtures || track.attachments.some(p => p.swivel) ? 3 : 2);
    if (track.workingSide !== undefined) expect([-1, 1]).toContain(track.workingSide);
    if (track.openHands) {
      expect(track.openHands.length).toBeGreaterThan(0);
      expect(new Set(track.openHands).size).toBe(track.openHands.length);
      for (const side of track.openHands) expect([-1, 1]).toContain(side);
    }
    if (track.focus) {
      expect(track.focus).toBe('tibialis anterior');
      expect(track.muscles).toEqual(['calves']);
    }
    if (track.bilateral) {
      expect(track.workingSide).toBeDefined();
      expect(track.muscles).toEqual(expect.arrayContaining(track.bilateral));
      expect(track.bilateral.length).toBeLessThan(track.muscles.length);
    }
    const samples = track.root.length;
    if (track.openSpans) {
      // In order, with a gap between two spans of a side, and never the whole demo with nothing to change.
      expect(track.openHands).toBeUndefined();
      expect(track.openSpans.length).toBeGreaterThan(0);
      for (const [i, [side, from, to]] of track.openSpans.entries()) {
        expect([-1, 1]).toContain(side);
        expect([from, to].every(Number.isInteger)).toBe(true);
        const [last, , end] = track.openSpans[i - 1] ?? [-1, 0, -1];
        expect(side).toBeGreaterThanOrEqual(last);
        expect(from).toBeGreaterThan(side === last ? end : -1);
        expect(to).toBeGreaterThan(from);
        expect(to).toBeLessThanOrEqual(samples);
      }
      expect(track.openSpans.some(([, from, to]) => to - from < samples)).toBe(true);
    }
    expect(samples).toBeGreaterThanOrEqual(2);
    const loop = track.loop !== false;
    expect(track.durationMs).toBe((loop ? samples : samples - 1) * 50);
    // A clip and a track for the same key show the same movement and equipment.
    const clip = videos[name];
    expect.assert(clip, 'Missing video for ' + name);
    expect(track.durationMs).toBe(clip.durationMs);
    expect(demo.variant).toBe(clip.variant);
    expect(loop).toBe(clip.loop !== false);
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
    if (track.elevation !== undefined) {
      expect(track.elevation).toBeGreaterThan(0);
      expect(track.elevation).toBeLessThan(45);
    }
    if (track.azimuth !== undefined) {
      expect(track.azimuth).toBeGreaterThan(0);
      expect(track.azimuth).toBeLessThan(180);
    }
    const placed = new Set<string>();
    for (const { prop, joint, offset, rotation, swivel } of track.attachments) {
      expect(demo.props).toContain(prop);
      placed.add(prop);
      if (joint !== undefined) expect(joints).toContain(joint);
      expect(offset).toHaveLength(3);
      if (swivel) {
        expect(joint).toMatch(/^hand-?1$/);
        expect(channelFault(swivel, samples), prop + ' swivel').toBeUndefined();
      }
      if (rotation) {
        expect(rotation).toHaveLength(4);
        expect(Math.abs(Math.hypot(...rotation) - 1)).toBeLessThan(1e-5);
      }
    }
    expect([...placed].sort()).toEqual([...demo.props].sort());
    for (const part of track.fixtures ?? []) {
      for (const anchor of part.shape === 'tube' ? [part.a, ...(part.via ?? []), part.b] : [part.a]) {
        if ('path' in anchor) {
          expect(anchor.path).toHaveLength(samples);
          expect(anchor.path.every(p => p.length === 3 && p.every(Number.isInteger))).toBe(true);
        } else {
          expect(anchor.point).toHaveLength(3);
          if (anchor.joint) expect(joints).toContain(anchor.joint);
        }
      }
      if (part.shape === 'tube') expect(part.radius).toBeGreaterThan(0);
      else {
        expect(part.size).toHaveLength(3);
        expect(part.size.every(v => v > 0)).toBe(true);
        if (part.swivel) {
          expect(part.rotation).toBeUndefined();
          expect(channelFault(part.swivel, samples), 'fixture swivel').toBeUndefined();
        }
        if (part.rotation) expect(Math.abs(Math.hypot(...part.rotation) - 1)).toBeLessThan(1e-5);
      }
    }
    expect(track.root.every((p) => p.length === 3 && p.every(Number.isInteger))).toBe(true);
    for (const [joint, values] of Object.entries(track.rotations)) {
      expect(joints).toContain(joint);
      expect(channelFault(values, samples), joint).toBeUndefined();
    }
  });
}
