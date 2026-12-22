import { readFileSync } from 'node:fs';
import { strFromU8, unzlibSync } from 'fflate';
import { Quaternion, Vector3 } from 'three';
import { expect, test } from 'vitest';
import manifest from '../data/howtos/rig.json';
import { BUILT_IN, libraryKey, mainMuscles } from './library';

/*
 * Movement checks for the squat, lunge and step-up demos, posed from the published tracks the way
 * the viewer does it. Skin, shoe and prop clearances need the mesh: see
 * tools/exercise-animation/squats_check.py.
 */
interface Motion {
  loop?: boolean;
  muscles: string[];
  attachments: { prop: string; joint?: string; offset: number[] }[];
  root: number[][];
  rotations: Record<string, number[][]>;
}
interface Joint { name?: string; translation?: number[]; children?: number[] }

const read = (file: string) => readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url));
const body = read(manifest.mannequin);
const { nodes } = JSON.parse(body.toString('utf8', 20, 20 + body.readUInt32LE(12))) as { nodes: Joint[] };
const pelvis = nodes.findIndex((node) => node.name === 'pelvis');

const demos = manifest.demos as Record<string, { variant?: string; props: string[]; track: string }>;
const motion = (key: string): Motion => JSON.parse(strFromU8(unzlibSync(read(demos[key]!.track))));

/** Joint positions in metres for every sample: +Y up, +Z the way the lifter faces. */
function poses(track: Motion): Record<string, Vector3>[] {
  return track.root.map((offset, sample) => {
    const at: Record<string, Vector3> = {};
    const walk = (index: number, parent: Vector3, turn: Quaternion) => {
      const { name = '', translation = [0, 0, 0], children = [] } = nodes[index]!;
      const place = new Vector3().fromArray(translation);
      if (index === pelvis) place.add(new Vector3().fromArray(offset).multiplyScalar(0.0001));
      at[name] = place.applyQuaternion(turn).add(parent);
      const own = new Quaternion().fromArray(track.rotations[name]?.[sample] ?? [0, 0, 0, 1]).normalize();
      for (const child of children) walk(child, at[name], turn.clone().multiply(own));
    };
    walk(pelvis, new Vector3(), new Quaternion());
    return at;
  });
}

const spread = (points: Vector3[]) => Math.max(...points.map((p) => p.distanceTo(points[0]!)));
const ANKLE = 0.09;

test('squat batch demos show the right load, setup and main muscles', () => {
  const expected: Record<string, { variant?: string; held: (string | undefined)[] }> = {
    'back squat': { held: ['barbell spine'] },
    'front squat': { variant: 'arms crossed', held: ['barbell spine'] },
    'dumbbell back squat': { variant: 'dumbbells at sides', held: ['dumbbell hand-1', 'dumbbell hand1'] },
    'walking lunge': { variant: 'dumbbells', held: ['dumbbell hand-1', 'dumbbell hand1'] },
    'step-up': { variant: 'dumbbells', held: ['bench floor', 'dumbbell hand-1', 'dumbbell hand1'] },
    'bodyweight squats': { held: [] },
    'jump squats': { held: [] },
    'dumbbell thrusters': { held: ['dumbbell hand-1', 'dumbbell hand1'] },
  };
  for (const [key, { variant, held }] of Object.entries(expected)) {
    const track = motion(key);
    expect(demos[key]!.variant, key).toBe(variant);
    expect(track.attachments.map(({ prop, joint = 'floor' }) => `${prop} ${joint}`).sort(), key).toEqual(held);
    const entry = BUILT_IN.find(({ name }) => libraryKey(name) === key)!;
    expect(track.muscles, key).toEqual([...mainMuscles(entry)].sort());
  }
});

test('the bar sits behind the neck for back squats and in front of it for front squats', () => {
  const bar = (key: string) => motion(key).attachments[0]!.offset;
  expect(bar('back squat')[2]).toBeLessThan(-0.1);
  expect(bar('front squat')[2]).toBeGreaterThan(0.1);
});

for (const key of ['back squat', 'front squat', 'dumbbell back squat', 'bodyweight squats', 'dumbbell thrusters']) {
  test(`${key} reaches parallel on planted feet`, () => {
    const frames = poses(motion(key));
    for (const side of ['1', '-1']) {
      expect(spread(frames.map((p) => p['foot' + side]!)), 'foot drift').toBeLessThan(0.002);
      const deepest = frames.reduce((a, b) => (b.pelvis!.y < a.pelvis!.y ? b : a));
      // The hip joint drops to within 5 cm of the knee joint: the thigh's crease is level with it.
      expect(deepest['thigh' + side]!.y - deepest['shin' + side]!.y).toBeLessThan(0.05);
      // Knees stay outside the ankles rather than caving in.
      for (const p of frames) expect(Math.abs(p['shin' + side]!.x)).toBeGreaterThan(Math.abs(p['foot' + side]!.x) - 0.06);
    }
  });
}

test('walking lunge alternates strides and only ever travels forward', () => {
  const track = motion('walking lunge');
  // A loop would have to drag the lifter back to the start.
  expect(track.loop).toBe(false);
  const frames = poses(track);
  for (let i = 1; i < frames.length; i++) {
    for (const joint of ['pelvis', 'foot1', 'foot-1']) {
      const step = frames[i]![joint]!.z - frames[i - 1]![joint]!.z;
      // Ankles rock back a hair as the heel of a planted foot comes down.
      expect(step, `${joint} at ${i}`).toBeGreaterThan(joint === 'pelvis' ? -0.001 : -0.01);
    }
  }
  const lowest = (from: number, to: number) => frames.slice(from, to).reduce((a, b) => (b.pelvis!.y < a.pelvis!.y ? b : a));
  const half = frames.length >> 1;
  const first = lowest(0, half);
  const second = lowest(half, frames.length);
  expect(first.foot1!.z - first['foot-1']!.z).toBeGreaterThan(0.6);
  expect(second['foot-1']!.z - second.foot1!.z).toBeGreaterThan(0.6);
  // The rear knee stops just above the floor.
  for (const knee of [first['shin-1']!, second.shin1!]) {
    expect(knee.y).toBeGreaterThan(0.07);
    expect(knee.y).toBeLessThan(0.15);
  }
  const end = frames.at(-1)!;
  expect(Math.abs(end.foot1!.z - end['foot-1']!.z)).toBeLessThan(0.01);
  expect(end.pelvis!.z - frames[0]!.pelvis!.z).toBeGreaterThan(1.5);
});

test('step-up keeps the lead foot on the bench while the other leaves the floor and returns', () => {
  const frames = poses(motion('step-up'));
  const lead = frames.map((p) => p['foot-1']!);
  expect(spread(lead)).toBeLessThan(0.002);
  expect(lead[0]!.y).toBeCloseTo(0.44 + ANKLE, 2);
  const trail = frames.map((p) => p.foot1!.y);
  expect(Math.min(...trail)).toBeCloseTo(ANKLE, 2);
  // Both feet rest on top together before the trailing foot goes back down.
  expect(trail.filter((y) => Math.abs(y - 0.53) < 0.003).length).toBeGreaterThanOrEqual(5);
  const top = frames.reduce((a, b) => (b.pelvis!.y > a.pelvis!.y ? b : a));
  expect(top.pelvis!.y - frames[0]!.pelvis!.y).toBeGreaterThan(0.4);
});

test('jump squats leave the floor in free fall and land in a squat', () => {
  const frames = poses(motion('jump squats'));
  // Pointed toes reach at most 21 cm below the ankle, so anything higher is airborne.
  const air = frames.map((p, i) => ({ p, i })).filter(({ p }) => Math.min(p.foot1!.y, p['foot-1']!.y) > 0.22);
  expect(air.length).toBeGreaterThanOrEqual(6);
  expect(air.at(-1)!.i - air[0]!.i).toBe(air.length - 1);
  const heights = air.map(({ p }) => p.thigh1!.y);
  for (let i = 2; i < heights.length; i++) {
    const gravity = (heights[i]! - 2 * heights[i - 1]! + heights[i - 2]!) / 0.05 ** 2;
    expect(gravity).toBeGreaterThan(-11);
    expect(gravity).toBeLessThan(-8.6);
  }
  expect(Math.max(...air.map(({ p }) => Math.abs(p.foot1!.y - p['foot-1']!.y)))).toBeLessThan(0.002);
});

test('dumbbell thrusters press overhead only once the legs have driven up', () => {
  const track = motion('dumbbell thrusters');
  const frames = poses(track);
  const height = (p: Record<string, Vector3>) => p.hand1!.y - p.arm1!.y;
  const standing = frames[0]!.pelvis!.y;
  const bottom = Math.min(...frames.map((p) => p.pelvis!.y));
  const deepest = frames.findIndex((p) => p.pelvis!.y === bottom);
  const pressing = frames.findIndex((p, i) => i > deepest && height(p) - height(frames[0]!) > 0.03);
  expect((frames[pressing]!.pelvis!.y - bottom) / (standing - bottom)).toBeGreaterThan(0.85);
  // Locked out above the shoulder.
  const top = frames.reduce((a, b) => (height(b) > height(a) ? b : a));
  expect(height(top)).toBeGreaterThan(0.57);
  expect(Math.abs(top.hand1!.z - top.arm1!.z)).toBeLessThan(0.05);
  // Let the shoulders rise with the press, without a last-second twist at the elbow.
  for (const side of [-1, 1]) {
    const shoulder = (p: Record<string, Vector3>) => p['arm' + side]!.y - p['scapula' + side]!.y;
    expect(shoulder(top) - shoulder(frames[0]!)).toBeGreaterThan(0.02);
    const turns = track.rotations['forearm' + side]!.map(q => new Quaternion().fromArray(q).normalize());
    for (const [i, q] of turns.entries()) expect(q.angleTo(turns.at(i - 1)!)).toBeLessThan(22 * Math.PI / 180);
  }
});
