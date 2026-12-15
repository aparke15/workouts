// Contact checks for the floor core and burpee demos, posed from the shipped assets.
import { readFileSync } from 'node:fs';
import { strFromU8, unzlibSync } from 'fflate';
import { Object3D, Quaternion, Vector3 } from 'three';
import { expect, test } from 'vitest';
import manifest from '../data/howtos/rig.json';

interface Node { name: string; translation?: number[]; children?: number[] }
type Pose = Record<string, Vector3>;
const PLANTED = 0.003; // metres a planted joint may wander
const media = (file: string) => readFileSync(new URL(`../../public/exercise-media/${file}`, import.meta.url));

const glb = media(manifest.mannequin);
const body = JSON.parse(glb.toString('utf8', 20, 20 + glb.readUInt32LE(12)));
const nodes: Node[] = body.nodes;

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
  const turns: Record<string, Quaternion>[] = [];
  const samples = track.root.map((root, i): Pose => {
    pelvis.position.fromArray(root).multiplyScalar(0.0001).add(rest);
    for (const joint of joints) {
      const q = track.rotations[joint.name]?.[i];
      if (q) joint.quaternion.fromArray(q).normalize();
    }
    pelvis.updateMatrixWorld(true);
    turns.push(Object.fromEntries(joints.map((joint) => [joint.name, joint.getWorldQuaternion(new Quaternion())])));
    return Object.fromEntries(joints.map((joint) => [joint.name, new Vector3().setFromMatrixPosition(joint.matrixWorld)]));
  });
  return { samples, turns, loop: track.loop !== false };
}

/** Trunk skin in the rest pose, with its one or two joint weights. */
function trunkSkin() {
  const { attributes } = body.meshes[0].primitives[0];
  const at = (name: string) => {
    const view = body.bufferViews[body.accessors[attributes[name]].bufferView];
    return { start: 28 + glb.readUInt32LE(12) + view.byteOffset, stride: view.byteStride ?? 4 };
  };
  const positions = at('POSITION'), owners = at('JOINTS_0'), weights = at('WEIGHTS_0');
  return Array.from({ length: body.accessors[attributes.POSITION].count }, (_, i) => {
    const p = positions.start + i * positions.stride, j = owners.start + i * owners.stride, w = weights.start + i * weights.stride;
    return {
      // Positions are stored at two metres per unit.
      rest: new Vector3(glb.readInt16LE(p), glb.readInt16LE(p + 2), glb.readInt16LE(p + 4)).multiplyScalar(2 / 32767),
      joints: [0, 1].map((k) => nodes[body.skins[0].joints[glb[j + k]!]]!.name),
      weights: [0, 1].map((k) => glb[w + k]! / 255),
    };
  }).filter(({ joints }) => joints[0] === 'pelvis' || joints[0] === 'spine' || joints[0]!.startsWith('scapula'));
}
const trunk = trunkSkin();
const backSkin = (low: number, high: number, inner: number, outer: number) => trunk.filter(({ rest }) =>
  rest.y >= low && rest.y <= high && Math.abs(rest.x) >= inner && Math.abs(rest.x) < outer && rest.z < -0.07);
// The lumbar hollow between the sacrum and the lowest ribs, and the skin over the shoulder blades.
const lumbar = backSkin(1, 1.2, 0, 0.07);
const blades = [-1, 1].map((side) => backSkin(1.27, 1.43, 0.05, 0.16).filter(({ rest }) => side * rest.x > 0));

/** Heights above the floor of some trunk skin, blended with dual quaternions like the viewer. */
function heights(skin: typeof trunk, pose: Pose, turn: Record<string, Quaternion>, rest: Pose) {
  const bones = Object.fromEntries(Object.keys(rest).map((name) => {
    const real = turn[name]!;
    const shift = pose[name]!.clone().sub(rest[name]!.clone().applyQuaternion(real));
    const dual = new Quaternion(shift.x, shift.y, shift.z, 0).multiply(real);
    return [name, { real, dual }];
  }));
  return skin.map((vertex) => {
    const real = new Quaternion(0, 0, 0, 0), dual = new Quaternion(0, 0, 0, 0);
    const first = bones[vertex.joints[0]!]!;
    vertex.weights.forEach((weight, k) => {
      if (!weight) return;
      const bone = bones[vertex.joints[k]!]!;
      const amount = bone.real.dot(first.real) < 0 ? -weight : weight;
      for (const axis of ['x', 'y', 'z', 'w'] as const) {
        real[axis] += bone.real[axis] * amount;
        dual[axis] += bone.dual[axis] * amount;
      }
    });
    const size = real.length();
    for (const q of [real, dual]) q.set(q.x / size, q.y / size, q.z / size, q.w / size);
    return vertex.rest.clone().applyQuaternion(real).y + dual.multiply(real.conjugate()).y;
  });
}

/** How the lower back and shoulder blades sit at every sample, in metres. */
function backContact(key: keyof typeof manifest.demos) {
  const { samples, turns } = poses(key);
  for (const [i, side] of ['scapula-1', 'scapula1'].entries()) {
    expect(blades[i]!.some(({ joints }) => joints[0] === side), side).toBe(true);
  }
  const rest: Pose = {};
  const place = (index: number, origin: Vector3) => {
    const node = nodes[index]!;
    rest[node.name] = origin.clone().add(new Vector3().fromArray(node.translation ?? [0, 0, 0]));
    node.children?.forEach((child) => place(child, rest[node.name]!));
  };
  place(nodes.findIndex(({ name }) => name === 'pelvis'), new Vector3());
  // Lying flat, the rearmost trunk skin touches the floor and the lumbar hollow keeps its rest gap.
  const floor = Math.min(...trunk.map((vertex) => vertex.rest.z));
  return samples.map((pose, i) => {
    const low = heights(lumbar, pose, turns[i]!, rest);
    return {
      touch: Math.min(...low),
      added: Math.max(...low.map((height, k) => height - (lumbar[k]!.rest.z - floor))),
      blades: blades.map((skin) => Math.min(...heights(skin, pose, turns[i]!, rest))),
    };
  });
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

test('hollow body hold keeps the lower back down with the shoulder blades up', () => {
  const contact = backContact('hollow body hold');
  // At no point does the lower back rise meaningfully above its height lying flat.
  expect(Math.max(...contact.map(({ added }) => added))).toBeLessThan(0.01);
  for (const { touch, blades } of contact.slice(36)) {
    expect(Math.abs(touch)).toBeLessThan(0.004);
    for (const height of blades) expect(height).toBeGreaterThan(0.045);
  }
});

test('crunches keep the lower back down while the shoulder blades lift', () => {
  const contact = backContact('crunches');
  expect(Math.max(...contact.map(({ added }) => added))).toBeLessThan(0.016);
  const top = contact[28]!;
  expect(Math.abs(top.touch)).toBeLessThan(0.004);
  for (const height of top.blades) expect(height).toBeGreaterThan(0.055);
  for (const height of contact[0]!.blades) expect(height).toBeLessThan(0.01);
});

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
  expect(lift).toBeGreaterThan(10);
  expect(lift).toBeLessThan(30);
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
