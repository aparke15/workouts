import { readFileSync } from 'node:fs';
import { inflateSync } from 'node:zlib';
import { Object3D, Quaternion, Vector3, type SkinnedMesh } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { expect, test } from 'vitest';
import rig from '../data/howtos/rig.json';

const media = (name: string) => readFileSync(new URL('../../public/exercise-media/' + name, import.meta.url));
const body = new Uint8Array(media(rig.mannequin)).buffer;
const shrugs = ['dumbbell shrug', 'barbell shrug', 'kettlebell shrug', 'behind the back barbell shrug'] as const;
const curls = ['reverse curl', 'dumbbell reverse curl'] as const;
const hangs = ['scapular pull ups', 'dead hang'] as const;
const underhand = ['barbell curl', 'close-grip barbell curl', 'seated dumbbell curl'] as const;
const lateral = ['lateral raise', 'bodyweight lateral raise', 'seated dumbbell lateral raise'] as const;
const front = ['barbell front raise', 'dumbbell front raise'] as const;
const point = (object: Object3D) => object.getWorldPosition(new Vector3());
const horizontal = (v: Vector3, w: Vector3) => Math.hypot(v.x - w.x, v.z - w.z);

// Decode the actual carrier offsets and both hands. Check between samples as
// well, including the last-to-first interval for loops.
async function poses(name: keyof typeof rig.demos) {
  const track = JSON.parse(inflateSync(media(rig.demos[name].track)).toString()) as {
    loop?: false; workingSide?: -1 | 1; root: number[][]; rotations: Record<string, number[][]>; muscles: string[];
    attachments: { prop: string; joint?: string; offset: number[]; rotation?: number[] }[];
  };
  const { scene } = await new GLTFLoader().parseAsync(body, '');
  const bone = (key: string) => scene.getObjectByName(key)!;
  const pelvis = bone('pelvis'), rest = pelvis.position.clone();
  const parts = track.attachments.map(({ prop, joint, offset, rotation }) => {
    const part = new Object3D();
    part.position.fromArray(offset);
    if (rotation) part.quaternion.fromArray(rotation).normalize();
    (joint ? bone(joint) : scene).add(part);
    return { prop, joint, part };
  });
  const shared = name === 'overhead tricep extension' ? parts.find(p => p.prop === 'dumbbell')!.part : undefined;
  const skin = bone('Athlete') as SkinnedMesh;
  const position = skin.geometry.getAttribute('position');
  const skull = shared ? Array.from({ length: position.count }, (_, i) => i)
    .filter(i => 2 * position.getY(i) > 1.60) : [];
  const roots = track.root.map(p => new Vector3().fromArray(p).multiplyScalar(0.0001).add(rest));
  const channels = Object.entries(track.rotations).map(([key, values]) =>
    ({ joint: bone(key), turns: values.map(q => new Quaternion().fromArray(q).normalize()) }));
  const count = roots.length;
  const frames = Array.from({ length: track.loop === false ? 2 * count - 1 : 2 * count }, (_, frame) => {
    const i = Math.floor(frame / 2), next = (i + 1) % count, t = frame / 2 - i;
    pelvis.position.lerpVectors(roots[i]!, roots[next]!, t);
    for (const { joint, turns } of channels) {
      if (t === 0 && (next !== 0 || track.loop !== false) && turns[i]!.angleTo(turns[next]!) > 0.16) {
        throw new Error(name + ' jumps at ' + joint.name + ' sample ' + i);
      }
      joint.quaternion.slerpQuaternions(turns[i]!, turns[next]!, t);
    }
    scene.updateMatrixWorld();
    if (shared) {
      // Bound the entire dumbbell by a cylinder, including the end caps.
      // Measure from the actual scalp at every sample and halfway between.
      const local = shared.matrixWorld.clone().invert();
      const gap = Math.min(...skull.map(i => {
        const p = skin.getVertexPosition(i, new Vector3()).applyMatrix4(local);
        return Math.max(Math.abs(p.x) - 0.146, Math.hypot(p.y, p.z) - 0.074);
      }));
      expect(gap).toBeGreaterThan(0.01);
    }
    const arms = [-1, 1].map(side => {
      const shoulder = point(bone('arm' + side)), elbow = point(bone('forearm' + side));
      const hand = bone('hand' + side), wrist = point(hand);
      const grip = hand.localToWorld(new Vector3(side * 0.006, -0.085, 0.003));
      const palm = new Vector3(0, 0, 1).applyQuaternion(hand.getWorldQuaternion(new Quaternion()));
      const bend = elbow.clone().sub(shoulder).angleTo(wrist.clone().sub(elbow));
      const weight = parts.find(p => p.joint === hand.name || p.prop === 'barbell');
      if (shared) {
        // The fists support opposite edges of the same upper plate.
        const local = shared.worldToLocal(grip.clone());
        expect(local.distanceTo(new Vector3(0.037, -side * 0.067, 0))).toBeLessThan(0.001);
      } else if (weight) {
        const center = point(weight.part);
        if (weight.prop === 'barbell') {
          const axis = new Vector3(1, 0, 0).applyQuaternion(weight.part.getWorldQuaternion(new Quaternion()));
          expect(Math.abs(axis.x)).toBeGreaterThan(0.99999);
          expect(Math.hypot(center.x, center.z - grip.z, center.y - grip.y)).toBeLessThan(0.001);
        } else {
          expect(center.distanceTo(grip)).toBeLessThan(0.001);
        }
      }
      const upper = bone('arm' + side).getWorldQuaternion(new Quaternion());
      return { side, shoulder, elbow, grip, palm, bend, upper, ankle: point(bone('foot' + side)) };
    });
    return { arms, head: point(bone('head')), hips: point(pelvis) };
  });
  return { frames, track };
}

test('overhead tricep extension bends only at the elbow without rolling the upper arms', async () => {
  const { frames, track } = await poses('overhead tricep extension');
  expect(track.muscles).toEqual(['triceps']);
  for (const [i, bottom] of frames[0]!.arms.entries()) {
    expect(bottom.grip.z).toBeLessThan(frames[0]!.head.z - 0.18);
    expect(frames[frames.length / 2]!.arms[i]!.grip.y).toBeGreaterThan(bottom.elbow.y + 0.25);
    for (const { arms } of frames) {
      expect(arms[i]!.elbow.distanceTo(bottom.elbow)).toBeLessThan(0.001);
      expect(arms[i]!.upper.angleTo(bottom.upper)).toBeLessThan(0.001);
    }
  }
});

test('chin-up maintains the underhand grip while pulling the elbows down to the ribs', async () => {
  const { frames } = await poses('chin-up');
  const start = frames[0]!, top = frames[frames.length / 2]!;
  expect(top.head.y - start.head.y).toBeGreaterThan(0.6);
  for (const [i, arm] of start.arms.entries()) {
    expect(arm.bend).toBeLessThan(0.2);
    const { elbow, shoulder } = top.arms[i]!;
    expect(elbow.y).toBeLessThan(shoulder.y - 0.16);
    expect(Math.abs(elbow.x - shoulder.x)).toBeLessThan(0.06);
    for (const { arms } of frames) {
      const { grip, palm, side } = arms[i]!;
      expect(grip.distanceTo(new Vector3(side * 0.236, 2.39, 0))).toBeLessThan(0.001);
      expect(palm.z).toBeLessThan(-0.9);
    }
  }
});

test.each(shrugs)('%s lifts vertically from both shoulders and pauses without bending the elbows', async name => {
  const { frames, track } = await poses(name);
  expect(track.muscles).toEqual(['traps']);
  const start = frames[0]!, top = frames[frames.length / 2]!;
  for (const [index, initial] of start.arms.entries()) {
    const peak = top.arms[index]!.shoulder.y;
    expect(peak - initial.shoulder.y).toBeGreaterThan(0.055);
    expect(frames.filter(f => Math.abs(f.arms[index]!.shoulder.y - peak) < 0.0001).length).toBeGreaterThan(18);
    for (const pose of frames) {
      const { grip, shoulder, bend, ankle, palm, side } = pose.arms[index]!;
      expect(bend).toBeLessThan(0.02);
      expect(horizontal(grip, initial.grip)).toBeLessThan(0.001);
      expect(Math.abs(grip.y - initial.grip.y - shoulder.y + initial.shoulder.y)).toBeLessThan(0.002);
      expect(pose.head.distanceTo(start.head) + ankle.distanceTo(initial.ankle)).toBeLessThan(0.001);
      if (name === 'barbell shrug') expect(grip.z).toBeGreaterThan(0.14);
      else if (name === 'behind the back barbell shrug') expect(grip.z).toBeLessThan(-0.155);
      else expect(-side * palm.x).toBeGreaterThan(0.99);
    }
  }
});

test.each(curls)('%s keeps the elbows still and the palms down through the curl', async name => {
  const { frames, track } = await poses(name);
  expect(track.muscles).toEqual(['biceps', 'forearms']);
  for (const [index, initial] of frames[0]!.arms.entries()) {
    expect(initial.palm.z).toBeLessThan(-0.94);
    expect(initial.bend).toBeLessThan(0.04);
    expect(frames[frames.length / 2]!.arms[index]!.grip.y - initial.grip.y).toBeGreaterThan(0.56);
    for (const pose of frames) {
      const { elbow, grip, palm, upper } = pose.arms[index]!;
      expect(elbow.distanceTo(initial.elbow)).toBeLessThan(0.001);
      expect(upper.angleTo(initial.upper)).toBeLessThan(0.001);
      expect(grip.z).toBeGreaterThan(0.145);
      if (Math.abs(grip.y - elbow.y) < 0.025) expect(palm.y).toBeLessThan(-0.99);
    }
  }
});

test.each(underhand)('%s holds the elbows and grip width steady with palms up', async name => {
  const { frames, track } = await poses(name);
  expect(track.muscles).toEqual(['biceps']);
  const width = frames[0]!.arms[1]!.grip.x * 2;
  if (name === 'barbell curl') expect(width).toBeCloseTo(0.48, 2);
  if (name === 'close-grip barbell curl') expect(width).toBeCloseTo(0.36, 2);
  for (const [index, initial] of frames[0]!.arms.entries()) {
    expect(initial.palm.z).toBeGreaterThan(0.95);
    expect(frames[frames.length / 2]!.arms[index]!.grip.y - initial.grip.y).toBeGreaterThan(0.55);
    for (const pose of frames) {
      const { elbow, grip, palm, upper } = pose.arms[index]!;
      expect(upper.angleTo(initial.upper)).toBeLessThan(0.001);
      expect(elbow.distanceTo(initial.elbow)).toBeLessThan(0.001);
      expect(Math.abs(grip.x - initial.grip.x)).toBeLessThan(0.001);
      if (Math.abs(grip.y - elbow.y) < 0.025) expect(palm.y).toBeGreaterThan(0.99);
    }
  }
});

test('single-arm hammer curl highlights and moves only the loaded arm', async () => {
  const { frames, track } = await poses('single-arm hammer curl');
  expect(track.attachments).toHaveLength(1);
  expect(track.attachments[0]).toMatchObject({ prop: 'dumbbell', joint: 'hand1' });
  expect(track.workingSide).toBe(1);
  const start = frames[0]!;
  expect(frames[frames.length / 2]!.arms[1]!.grip.y - start.arms[1]!.grip.y).toBeGreaterThan(0.55);
  for (const { arms, hips, head } of frames) {
    const loaded = arms[1]!;
    expect(arms[0]!.grip.distanceTo(start.arms[0]!.grip)).toBeLessThan(0.001);
    expect(loaded.elbow.distanceTo(start.arms[1]!.elbow)).toBeLessThan(0.001);
    expect(loaded.upper.angleTo(start.arms[1]!.upper)).toBeLessThan(0.001);
    expect(loaded.palm.x).toBeLessThan(-0.99);
    expect(head.distanceTo(start.head) + hips.distanceTo(start.hips)).toBeLessThan(0.001);
  }
});

test.each([...front, ...lateral])('%s stops at shoulder height with the same soft elbow bend', async name => {
  const { frames, track } = await poses(name);
  const forward = name.includes('front');
  expect(track.muscles).toEqual([forward ? 'front delts' : 'side delts']);
  if (name === 'bodyweight lateral raise') expect(track.attachments).toHaveLength(0);
  for (const [i, initial] of frames[0]!.arms.entries()) {
    const peak = frames[frames.length / 2]!.arms[i]!;
    expect(initial.bend).toBeGreaterThan(0.15);
    expect(initial.bend).toBeLessThan(0.32);
    expect(Math.abs(peak.grip.y - peak.shoulder.y)).toBeLessThan(0.012);
    expect(peak.palm.y).toBeLessThan(-0.98);
    expect(forward ? peak.grip.z - initial.grip.z : Math.abs(peak.grip.x - initial.grip.x)).toBeGreaterThan(0.47);
    for (const pose of frames) {
      const { grip, bend, ankle } = pose.arms[i]!;
      expect(Math.abs(initial.bend - bend)).toBeLessThan(0.001);
      expect(ankle.distanceTo(initial.ankle)).toBeLessThan(0.001);
      expect(grip.y).toBeLessThanOrEqual(peak.grip.y + 0.001);
      expect(Math.abs(forward ? grip.x - initial.grip.x : grip.z - initial.grip.z)).toBeLessThan(0.001);
    }
  }
});

test.each(hangs)('%s keeps both hands on the rail with straight elbows', async name => {
  const { frames, track } = await poses(name);
  const start = frames[0]!, end = frames.at(-1)!;
  for (const { hips, arms } of frames) {
    expect(horizontal(hips, start.hips)).toBeLessThan(0.001);
    for (const { side, grip, bend, palm } of arms) {
      expect(grip.distanceTo(new Vector3(side * 0.29, 2.39, 0))).toBeLessThan(0.001);
      expect(bend).toBeLessThan(0.02);
      expect(palm.z).toBeGreaterThan(0.99);
    }
  }
  if (name === 'dead hang') {
    expect(track.loop).toBe(false);
    expect(track.muscles).toEqual(['forearms']);
    const bench = track.attachments.find(p => p.prop === 'bench')!.offset[0]!;
    const foot = start.arms[0]!.ankle;
    expect(foot.x).toBeCloseTo(bench, 3);
    expect(foot.y - 0.09).toBeCloseTo(0.44, 3);
    for (const { arms } of frames) {
      if (arms[0]!.ankle.x < bench + 0.21) expect(arms[0]!.ankle.y).toBeGreaterThan(0.529);
    }
    expect(end.arms[0]!.ankle.x).toBeGreaterThan(bench + 0.21);
    expect(end.hips.y).toBeLessThan(start.hips.y - 0.035);
    expect(frames.slice(-80).every(f => f.hips.equals(end.hips) && f.arms[0]!.ankle.equals(end.arms[0]!.ankle))).toBe(true);
  } else {
    expect(track.muscles).toEqual(['lats', 'traps']);
    const top = frames[frames.length / 2]!;
    expect(top.hips.y - start.hips.y).toBeGreaterThan(0.05);
    expect(top.arms[0]!.shoulder.z).toBeLessThan(start.arms[0]!.shoulder.z - 0.02);
    expect(end.hips.distanceTo(start.hips)).toBeLessThan(0.001);
  }
});
