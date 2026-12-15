// Contact checks for the floor core and burpee demos, posed from the shipped assets.
import { readFileSync } from 'node:fs';
import { strFromU8, unzlibSync } from 'fflate';
import { Object3D, Vector3 } from 'three';
import { expect, test } from 'vitest';
import manifest from '../data/howtos/rig.json';

interface Node { name: string; translation?: number[]; children?: number[] }
type Pose = Record<string, Vector3>;
const PLANTED = 0.003; // metres a planted joint may wander
const media = (file: string) => readFileSync(new URL(`../../public/exercise-media/${file}`, import.meta.url));

const glb = media(manifest.mannequin);
const nodes: Node[] = JSON.parse(glb.toString('utf8', 20, 20 + glb.readUInt32LE(12))).nodes;

/** Joint positions at every sample, applied the way the viewer does. */
function poses(key: keyof typeof manifest.demos) {
  const track = JSON.parse(strFromU8(unzlibSync(media(manifest.demos[key].track)))) as {
    loop?: boolean; root: number[][]; rotations: Record<string, number[][]>;
  };
  const joints = nodes.map((node) => {
    const joint = new Object3D();
    joint.name = node.name;
    joint.position.fromArray(node.translation ?? [0, 0, 0]);
    return joint;
  });
  nodes.forEach((node, i) => node.children?.forEach((child) => joints[i]!.add(joints[child]!)));
  const pelvis = joints.find((joint) => joint.name === 'pelvis')!;
  const rest = pelvis.position.clone();
  const samples = track.root.map((root, i): Pose => {
    pelvis.position.fromArray(root).multiplyScalar(0.0001).add(rest);
    for (const joint of joints) {
      const q = track.rotations[joint.name]?.[i];
      if (q) joint.quaternion.fromArray(q).normalize();
    }
    pelvis.updateMatrixWorld(true);
    return Object.fromEntries(joints.map((joint) => [joint.name, new Vector3().setFromMatrixPosition(joint.matrixWorld)]));
  });
  return { samples, loop: track.loop !== false };
}

const drift = (samples: Pose[], joint: string, from = samples[0]!) =>
  Math.max(...samples.map((pose) => pose[joint]!.distanceTo(from[joint]!)));
const hands = ['hand-1', 'hand1'];
const feet = ['foot-1', 'foot1'];

for (const key of ['side plank', 'hollow body hold'] as const) {
  test(`${key} sets up once, then holds still`, () => {
    const { samples, loop } = poses(key);
    expect(loop).toBe(false);
    const hold = samples.slice(36);
    expect(hold.length * 50).toBeGreaterThanOrEqual(1500);
    for (const { name } of nodes) expect(drift(hold, name), name).toBeLessThan(0.0005);
    expect(Math.max(...nodes.map(({ name }) => drift(samples, name)))).toBeGreaterThan(0.1);
  });
}

test('side plank pivots on a fixed elbow and forearm', () => {
  const { samples } = poses('side plank');
  for (const joint of ['forearm-1', 'hand-1']) expect(drift(samples, joint), joint).toBeLessThan(PLANTED);
});

test('crunches curl the trunk without sitting up', () => {
  const { samples } = poses('crunches');
  for (const foot of feet) expect(drift(samples, foot), foot).toBeLessThan(PLANTED);
  const trunk = samples.map((pose) => {
    const line = pose.head!.clone().sub(pose.spine!);
    return Math.atan2(line.y, -line.z) * 180 / Math.PI;
  });
  const lift = Math.max(...trunk) - Math.min(...trunk);
  expect(lift).toBeGreaterThan(20);
  expect(lift).toBeLessThan(50);
  // The hips stay put; a sit-up would carry them up and forward over the feet.
  expect(drift(samples, 'pelvis')).toBeLessThan(0.04);
});

test('russian twists turn the ribcage both ways over a steady base', () => {
  const { samples } = poses('russian twists');
  for (const foot of feet) expect(drift(samples, foot), foot).toBeLessThan(PLANTED);
  const turn = samples.map((pose) => {
    const line = (a: string, b: string) => pose[a]!.clone().sub(pose[b]!);
    const shoulders = line('arm1', 'arm-1'), hips = line('thigh1', 'thigh-1'), up = line('head', 'spine');
    return Math.sign(hips.clone().cross(shoulders).dot(up)) * hips.angleTo(shoulders) * 180 / Math.PI;
  });
  expect(Math.max(...turn)).toBeGreaterThan(30);
  expect(Math.min(...turn)).toBeLessThan(-30);
});

test('mountain climbers keep both hands and one foot planted', () => {
  const { samples } = poses('mountain climbers');
  for (const hand of hands) expect(drift(samples, hand), hand).toBeLessThan(PLANTED);
  for (const foot of feet) expect(drift(samples, foot), foot).toBeGreaterThan(0.3);
  for (const pose of samples) {
    expect(Math.min(...feet.map((foot) => drift([pose], foot, samples[0])))).toBeLessThan(PLANTED);
  }
});

test('shoulder taps reach across while the other hand and both feet stay planted', () => {
  const { samples } = poses('high-plank shoulder taps');
  for (const foot of feet) expect(drift(samples, foot), foot).toBeLessThan(PLANTED);
  for (const pose of samples) {
    expect(Math.min(...hands.map((hand) => drift([pose], hand, samples[0])))).toBeLessThan(PLANTED);
  }
  for (const [hand, shoulder] of [['hand-1', 'arm1'], ['hand1', 'arm-1']] as const) {
    expect(Math.min(...samples.map((pose) => pose[hand]!.distanceTo(pose[shoulder]!)))).toBeLessThan(0.25);
  }
});

test('burpees squat, plank on fixed hands, return and leave the floor', () => {
  const { samples } = poses('burpees');
  const planted = samples.slice(17, 51);
  for (const hand of hands) expect(drift(planted, hand), hand).toBeLessThan(PLANTED);
  const start = samples[0]!, plank = samples[34]!, peak = samples[64]!;
  for (const foot of feet) {
    expect(drift(samples.slice(0, 8), foot), foot).toBeLessThan(PLANTED);
    expect(start[foot]!.z - plank[foot]!.z, foot).toBeGreaterThan(0.6);
    expect(peak[foot]!.y - start[foot]!.y, foot).toBeGreaterThan(0.1);
  }
  const height = (pose: Pose) => pose.head!.y - pose.pelvis!.y;
  expect(height(plank)).toBeLessThan(height(start) / 2);
});

test.each(['crunches', 'russian twists', 'mountain climbers', 'high-plank shoulder taps', 'burpees'] as const)(
  '%s loops without a seam', (key) => {
    const { samples, loop } = poses(key);
    expect(loop).toBe(true);
    const step = (i: number) => Math.max(...nodes.map(({ name }) =>
      samples[i]![name]!.distanceTo(samples[(i + 1) % samples.length]![name]!)));
    const steps = samples.map((_, i) => step(i));
    expect(steps.at(-1)).toBeLessThanOrEqual(Math.max(...steps.slice(0, -1)));
  });
