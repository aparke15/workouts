import { readFileSync } from 'node:fs';
import { inflateSync } from 'node:zlib';
import { Object3D, Quaternion, Vector3 } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { expect, test } from 'vitest';
import rig from '../data/howtos/rig.json';

const media = (file: string) => readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url));

interface Track {
  loop?: boolean;
  root: number[][];
  rotations: Record<string, number[][]>;
  attachments: { prop: string; joint?: string; offset: number[]; rotation?: number[] }[];
}

// Exercise the published joint hierarchy and quantized samples, including the
// halfway pose between keys where a stationary contact can drift during SLERP.
async function poses(key: keyof typeof rig.demos) {
  const track: Track = JSON.parse(inflateSync(media(rig.demos[key].track)).toString());
  const { scene } = await new GLTFLoader().parseAsync(Uint8Array.from(media(rig.mannequin)).buffer, '');
  const bone = (name: string) => scene.getObjectByName(name)!;
  const rest = bone('pelvis').position.clone();
  const bar = new Object3D();
  const attachment = track.attachments.find((a) => a.prop === 'barbell');
  if (attachment?.joint) {
    bar.position.fromArray(attachment.offset);
    if (attachment.rotation) bar.quaternion.fromArray(attachment.rotation).normalize();
    bone(attachment.joint).add(bar);
  }
  const channels = Object.entries(track.rotations).map(([name, values]) => ({
    joint: bone(name), keys: values.map((q) => new Quaternion().fromArray(q).normalize()),
  }));
  const positions = track.root.map((v) => new Vector3().fromArray(v).multiplyScalar(0.0001).add(rest));
  const length = positions.length;
  const frames = Array.from({ length: 2 * length }, (_, frame) => {
    const i = Math.floor(frame / 2);
    const j = track.loop === false ? Math.min(i + 1, length - 1) : (i + 1) % length;
    const t = frame % 2 / 2;
    bone('pelvis').position.lerpVectors(positions[i]!, positions[j]!, t);
    for (const { joint, keys } of channels) joint.quaternion.slerpQuaternions(keys[i]!, keys[j]!, t);
    scene.updateMatrixWorld();
    const point = (name: string, v = new Vector3()) => v.applyMatrix4(bone(name).matrixWorld);
    // The rigid grip centre and palm direction from pose.py in glTF axes.
    const arm = (side: number) => ({
      grip: point('hand' + side, new Vector3(side * 0.006, -0.085, 0.003)),
      palm: new Vector3(0, 0, 1).transformDirection(bone('hand' + side).matrixWorld),
      // The arm pivot is carried by the shoulder blade. Ignore changes in body angle.
      shoulder: bone('spine').worldToLocal(point('arm' + side)),
    });
    return {
      left: arm(-1), right: arm(1), shoulder: point('arm1'), knee: point('shin-1'), foot: point('foot1'),
      chin: point('head', new Vector3(0, 0.062, 0.065)), // Base of the jaw in figure.py, relative to the head joint.
      bar: bar.matrixWorld.clone(),
      pelvis: bone('pelvis').quaternion.clone(), height: bone('pelvis').position.y,
    };
  });
  return { track, frames };
}

for (const key of ['pull-up', 'chin-up', 'pull-up negatives', 'hanging leg raise'] as const) {
  test(key + ' maintains the fixed grip through the full range', async () => {
    const { track, frames } = await poses(key);
    const underhand = key === 'chin-up';
    expect(track.attachments).toEqual([{ prop: 'pull-up-bar', offset: [0, 1.195, 0] }]);
    for (const { left, right } of frames) {
      for (const [side, hand] of [[-1, left], [1, right]] as const) {
        const target = new Vector3(side * (underhand ? 0.236 : 0.31), 2.39, 0);
        expect(hand.grip.distanceTo(target)).toBeLessThan(0.001);
        expect(hand.palm.z * (underhand ? -1 : 1)).toBeGreaterThan(0.95);
      }
    }
    const start = frames[0]!;
    if (key !== 'hanging leg raise') {
      const peak = frames.reduce((a, b) => a.height > b.height ? a : b);
      const hang = frames.reduce((a, b) => a.height < b.height ? a : b);
      expect(peak.chin.y).toBeGreaterThan(2.39 + 0.017); // Top of the rail, including the radius.
      for (const side of ['left', 'right'] as const) {
        expect(hang[side].shoulder.y - peak[side].shoulder.y).toBeGreaterThan(0.015);
      }
    }
    if (key === 'hanging leg raise') {
      const peak = frames.reduce((a, b) => a.foot.y > b.foot.y ? a : b);
      expect(peak.foot.y).toBeGreaterThan(peak.height + 0.3);
      expect(peak.pelvis.angleTo(start.pelvis)).toBeGreaterThan(0.45);
      expect(Math.max(...frames.map((p) => p.shoulder.distanceTo(start.shoulder)))).toBeLessThan(0.001);
    } else if (key === 'pull-up negatives') {
      expect(track.loop).toBe(false);
      expect(start.height - frames.at(-1)!.height).toBeGreaterThan(0.55);
      for (const [i, p] of frames.entries()) if (i) expect(p.height).toBeLessThanOrEqual(frames[i - 1]!.height);
    } else {
      expect(Math.max(...frames.map((p) => p.height)) - start.height).toBeGreaterThan(0.55);
      expect(start.height).toBe(frames.at(-1)!.height);
    }
  });
}

test('both grips follow the level bar up to the ribs', async () => {
  const row = await poses('barbell row');
  const top = row.frames.reduce((a, b) => a.right.grip.y > b.right.grip.y ? a : b);
  for (const side of ['left', 'right'] as const) {
    expect(row.frames[0]![side].shoulder.z - top[side].shoulder.z).toBeGreaterThan(0.025);
  }
  for (const { left, right, bar } of row.frames) {
    expect(left.grip.distanceTo(new Vector3(-0.285, 0, 0).applyMatrix4(bar))).toBeLessThan(0.001);
    expect(right.grip.distanceTo(new Vector3(0.285, 0, 0).applyMatrix4(bar))).toBeLessThan(0.001);
    expect(Math.abs(right.grip.y - left.grip.y)).toBeLessThan(0.001);
  }
  expect(Math.max(...row.frames.map((p) => p.right.grip.y)) - row.frames[0]!.right.grip.y).toBeGreaterThan(0.4);
});

test('the one-arm row keeps three points of support as the bell travels back', async () => {
  const brace = await poses('dumbbell row');
  const top = brace.frames.reduce((a, b) => a.right.grip.y > b.right.grip.y ? a : b);
  expect(brace.frames[0]!.right.shoulder.z - top.right.shoulder.z).toBeGreaterThan(0.025);
  expect(brace.frames[0]!.left.shoulder.distanceTo(top.left.shoulder)).toBeLessThan(0.001);
  for (const { left, knee, foot } of brace.frames) {
    expect(left.grip.distanceTo(brace.frames[0]!.left.grip)).toBeLessThan(0.001);
    expect(knee.distanceTo(brace.frames[0]!.knee)).toBeLessThan(0.001);
    expect(foot.distanceTo(brace.frames[0]!.foot)).toBeLessThan(0.001);
  }
  expect(brace.frames[0]!.right.grip.z - Math.min(...brace.frames.map((p) => p.right.grip.z))).toBeGreaterThan(0.25);
});

test('hammer curls keep both palms inward through the lift', async () => {
  const curl = await poses('hammer curl');
  for (const { left, right } of curl.frames) {
    expect(left.palm.x).toBeGreaterThan(0.99);
    expect(right.palm.x).toBeLessThan(-0.99);
  }
  for (const side of ['left', 'right'] as const) {
    expect(Math.max(...curl.frames.map((p) => p[side].grip.y)) - curl.frames[0]![side].grip.y).toBeGreaterThan(0.5);
  }
});
