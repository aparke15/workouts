import { readFileSync } from 'node:fs';
import { strFromU8, unzlibSync } from 'fflate';
import { Euler, Object3D, Quaternion, Vector3 } from 'three';
import { describe, expect, test } from 'vitest';
import rig from '../data/howtos/rig.json';

// Replays the published tracks through the rig's joints to hold the contacts and
// form points the press how-tos describe. glTF axes: +Y up, the figure facing +Z.
const media = (file: string) => readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url));

interface Motion {
  attachments: { prop: string; joint?: string; offset: number[]; rotation?: number[] }[];
  root: number[][];
  rotations: Record<string, number[][]>;
}
type Key = keyof typeof rig.demos;

function replay(key: Key) {
  const motion: Motion = JSON.parse(strFromU8(unzlibSync(media(rig.demos[key].track))));
  const body = media(rig.mannequin);
  const doc = JSON.parse(body.toString('utf8', 20, 20 + body.readUInt32LE(12)));
  const nodes: { name: string; translation?: number[]; children?: number[] }[] = doc.nodes;
  const joints = new Map(nodes.map((node) => {
    const joint = new Object3D();
    joint.position.fromArray(node.translation ?? [0, 0, 0]);
    return [node.name, joint];
  }));
  for (const node of nodes) for (const child of node.children ?? []) joints.get(node.name)!.add(joints.get(nodes[child]!.name)!);
  const scene = new Object3D().add(joints.get('pelvis')!);
  const held = motion.attachments.map(({ prop, joint, offset, rotation }) => {
    const item = new Object3D();
    item.position.fromArray(offset);
    if (rotation) item.quaternion.fromArray(rotation).normalize();
    (joint ? joints.get(joint)! : scene).add(item);
    return { prop, joint, item };
  });
  const pelvis = joints.get('pelvis')!;
  const rest = pelvis.position.clone();
  return motion.root.map((offset, i) => {
    pelvis.position.fromArray(offset).multiplyScalar(0.0001).add(rest);
    for (const [name, samples] of Object.entries(motion.rotations)) joints.get(name)!.quaternion.fromArray(samples[i]!).normalize();
    scene.updateMatrixWorld(true);
    // Snapshot every joint now. The objects move on to the next sample.
    const posed = new Map([...joints].map(([name, joint]) => [name, {
      at: joint.getWorldPosition(new Vector3()), turn: joint.getWorldQuaternion(new Quaternion()),
    }]));
    const at = (name: string) => posed.get(name)!.at.clone();
    const turn = (name: string) => posed.get(name)!.turn;
    // The rest-pose grip centre, as in pose.py's Pose.grip.
    const grip = (side: 1 | -1) => joints.get('hand' + side)!.localToWorld(new Vector3(side * 0.006, -0.085, 0.003));
    const flexion = (side: 1 | -1) => {
      const elbow = at('forearm' + side);
      return elbow.clone().sub(at('arm' + side)).angleTo(at('hand' + side).sub(elbow)) * 180 / Math.PI;
    };
    const props = held.map(({ prop, joint, item }) => ({
      prop, joint, at: item.getWorldPosition(new Vector3()),
      axis: new Vector3(1, 0, 0).applyQuaternion(item.getWorldQuaternion(new Quaternion())),
    }));
    return { at, turn, grip: [grip(1), grip(-1)] as const, flexion: [flexion(1), flexion(-1)] as const, props, joints: posed };
  });
}

const spread = (points: Vector3[]) => Math.max(...points.map((p) => p.distanceTo(points[0]!)));
const floorPresses: Key[] = ['dumbbell bench press', 'incline dumbbell press', 'chest fly', 'overhead press', 'dumbbell shoulder press', 'skull crusher'];

describe.each([...floorPresses, 'dip' as Key])('%s', (key) => {
  const frames = replay(key);
  const middle = frames[frames.length / 2]!;

  test('loops without a jump and stays symmetric', () => {
    const steps = frames.map((frame, i) => Math.max(...[...frame.joints].map(([name, joint]) =>
      joint.turn.angleTo(frames[(i + 1) % frames.length]!.joints.get(name)!.turn))));
    // Every step, the seam included, is a small turn, and the seam falls in the pause at the top.
    expect(Math.max(...steps)).toBeLessThan(12 * Math.PI / 180);
    expect(steps.at(-1)!).toBeLessThan(0.2 * Math.PI / 180);
    for (const { grip: [left, right] } of frames) {
      expect(left.distanceTo(new Vector3(-right.x, right.y, right.z))).toBeLessThan(0.001);
    }
  });

  test('extends at the top and bends the elbows as described', () => {
    const top = frames[0]!.flexion[0];
    if (key === 'chest fly') {
      for (const { flexion } of frames) expect(Math.abs(flexion[0] - 25)).toBeLessThan(0.2);
    } else {
      expect(top).toBeLessThan(18);
      expect(middle.flexion[0]).toBeGreaterThan(100);
    }
  });

  test('holds its contacts', () => {
    if (key === 'dip') {
      // Both fists stay on the bars and the legs stay off the floor.
      for (const side of [0, 1]) expect(spread(frames.map((frame) => frame.grip[side]!))).toBeLessThan(0.001);
      for (const { at } of frames) expect(Math.min(at('foot1').y, at('shin1').y)).toBeGreaterThan(0.3);
      return;
    }
    for (const side of [1, -1]) expect(spread(frames.map(({ at }) => at('foot' + side)))).toBeLessThan(0.001);
    if (key !== 'overhead press') expect(spread(frames.map(({ at }) => at('pelvis')))).toBeLessThan(0.001);
    for (const { props, grip } of frames) {
      for (const { prop, joint, at, axis } of props) {
        if (prop === 'barbell') {
          // One level bar through both fists.
          expect(Math.abs(axis.y) + Math.abs(axis.z)).toBeLessThan(0.002);
          for (const hand of grip) expect(Math.hypot(hand.y - at.y, hand.z - at.z)).toBeLessThan(0.002);
        } else if (prop === 'dumbbell') {
          expect(at.distanceTo(grip[joint === 'hand1' ? 0 : 1])).toBeLessThan(0.002);
        }
      }
    }
  });
});

test('the presses keep their distinct paths', () => {
  const up = new Vector3(0, 1, 0);
  const lean = (key: Key, i: number) => {
    const { at } = replay(key)[i]!;
    return at('hand1').sub(at('forearm1')).angleTo(up) * 180 / Math.PI;
  };
  // Forearms stand under the dumbbells at the bottom.
  for (const key of ['dumbbell bench press', 'incline dumbbell press', 'dumbbell shoulder press'] as Key[]) {
    expect(lean(key, 36), key).toBeLessThan(2);
    // The bells never meet: each is 0.146 m from its centre to the end.
    for (const { grip } of replay(key)) expect(grip[0].x).toBeGreaterThan(0.18);
  }
  // Handles run along the bench in the fly, with room for both 0.074 m bells.
  for (const { grip } of replay('chest fly')) expect(grip[0].x).toBeGreaterThan(0.09);

  // Only the forearms move in a skull crusher, and the bar passes behind the head.
  const crusher = replay('skull crusher');
  expect(Math.max(...crusher.map(({ turn }) => turn('arm1').angleTo(crusher[0]!.turn('arm1'))))).toBeLessThan(0.2 * Math.PI / 180);
  const low = crusher[36]!;
  const crown = low.joints.get('head')!.at.clone().add(new Vector3(0, 0.302, 0).applyQuaternion(low.turn('head')));
  expect(low.props.find(({ prop }) => prop === 'barbell')!.at.z).toBeLessThan(crown.z);

  // The overhead bar travels almost straight up and finishes over the mid-foot.
  const bar = replay('overhead press').map(({ props }) => props[0]!.at);
  expect(Math.max(...bar.map((p) => p.z)) - Math.min(...bar.map((p) => p.z))).toBeLessThan(0.08);
  expect(Math.abs(bar[0]!.z - 0.04)).toBeLessThan(0.03);

  // A dip stops with the shoulders level with the elbows.
  const bottom = replay('dip')[36]!;
  expect(Math.abs(bottom.at('arm1').y - bottom.at('forearm1').y)).toBeLessThan(0.02);
});

test('one adjustable bench serves the incline and the upright press', () => {
  const angle = (key: Key) => {
    const motion: Motion = JSON.parse(strFromU8(unzlibSync(media(rig.demos[key].track))));
    const { rotation } = motion.attachments.find(({ prop }) => prop === 'backrest')!;
    return new Euler().setFromQuaternion(new Quaternion().fromArray(rotation!)).x * 180 / Math.PI;
  };
  expect(angle('incline dumbbell press')).toBeCloseTo(30, 1);
  expect(angle('dumbbell shoulder press')).toBeCloseTo(80, 1);
});
