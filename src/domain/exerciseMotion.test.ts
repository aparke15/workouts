/** Catalog-wide checks on how each demo starts, stops and moves from one sample to the next. */
import { readFileSync } from 'node:fs';
import { strFromU8, unzlibSync } from 'fflate';
import { Quaternion, Vector3 } from 'three';
import { expect, test } from 'vitest';
import manifest from '../data/howtos/rig.json';
import clips from '../data/howtos/animations.json';
import { stillPosition } from './exerciseAnimation';
import { BUILT_IN, libraryKey } from './library';

interface Node { name: string; children?: number[]; translation: [number, number, number] }
interface Track { loop?: false; root: number[][]; rotations: Record<string, number[][]> }
type Pose = Record<string, { at: Vector3; turn: Quaternion }>;

const media = (file: string) => readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url));
const demos = manifest.demos as Record<string, { track: string; preview?: number }>;
const videos = clips.clips as Record<string, { loop?: false; preview?: number }>;
const glb = media(manifest.mannequin);
const body = JSON.parse(glb.toString('utf8', 20, 20 + glb.readUInt32LE(12)));
const nodes: Node[] = body.nodes;
// Parents come before their children in the skin.
const joints = (body.skins[0].joints as number[]).map((index) => ({
  name: nodes[index]!.name,
  offset: new Vector3(...nodes[index]!.translation),
  parent: nodes.find((node) => node.children?.includes(index) && body.skins[0].joints.includes(nodes.indexOf(node)))?.name,
}));

const cache = new Map<string, { loop: boolean; poses: Pose[] }>();
function load(key: string) {
  const known = cache.get(key);
  if (known) return known;
  const track: Track = JSON.parse(strFromU8(unzlibSync(media(demos[key]!.track))));
  const poses = track.root.map((root, i) => {
    const pose: Pose = {};
    for (const { name, offset, parent } of joints) {
      const turn = new Quaternion().fromArray(track.rotations[name]?.[i] ?? [0, 0, 0, 1]).normalize();
      const from = parent && pose[parent];
      pose[name] = from
        ? { at: offset.clone().applyQuaternion(from.turn).add(from.at), turn: from.turn.clone().multiply(turn) }
        : { at: offset.clone().add(new Vector3().fromArray(root).multiplyScalar(0.0001)), turn };
    }
    return pose;
  });
  const demo = { loop: track.loop !== false, poses };
  cache.set(key, demo);
  return demo;
}

/** Largest distance between matching joints in metres. The lifter's position in the room is optional. */
function apart(a: Pose, b: Pose, inPlace = false) {
  const shift = inPlace ? a.pelvis!.at.clone().sub(b.pelvis!.at) : new Vector3();
  return Math.max(...joints.map(({ name }) => a[name]!.at.distanceTo(b[name]!.at.clone().add(shift))));
}

// Timed work made of repeated movement. Every other timed exercise is a hold,
// stretch, carry or jump that plays once and stops.
const REPEATED = [
  'mountain climbers', 'burpees', 'jumping jacks', 'high knees', 'jump rope', 'stationary bike', 'rowing machine',
  'stair climber', 'front-to-back leg swing', 'lateral leg swing', 'treadmill running', 'treadmill', 'elliptical',
  'elliptical trainer', 'incline treadmill walk', 'air bike', 'weighted jumping jacks', 'seal jacks', 'butt kickers',
  'heel flicks', 'skierg', 'battle ropes', 'battle rope double slam', 'jump lunges', 'compass jump', 'skaters',
  'cat-cow', 'plank jack', 'twisted mountain climbers', 'crab crawl', 'thoracic bridge', 'standing side bend flow',
  'torso twists', 'pilates roll down', 'banded shoulder stretch', 'standing forward fold to half lift',
  'half-kneeling hip flexor rock', 'low lunge to half split', "world's greatest stretch", 'thread the needle flow',
  'downward dog pedal', 'downward dog to low lunge', '90/90 switch', 'pilates spine stretch forward',
  'pilates spine twist', 'pilates saw', 'bodyweight squats', 'dumbbell thrusters', 'jump squats', 'crunches',
  'russian twists', 'high-plank shoulder taps', 'fast skip', 'carioca', 'wall sprint drill',
];

test('timed exercises repeat only when the movement itself repeats', () => {
  const timed = BUILT_IN.filter((entry) => entry.metric === 'time').map((entry) => libraryKey(entry.name));
  expect(timed.filter((key) => load(key).loop).sort()).toEqual([...REPEATED].sort());
});

test('a movement that plays once stops on its key pose or names one to preview', () => {
  const wrong: string[] = [];
  for (const [key, { preview }] of Object.entries(demos)) {
    const { loop, poses } = load(key);
    // The video opens on the same pose as the 3D demo.
    expect(videos[key]!.preview, key).toBe(preview);
    if (preview !== undefined) {
      expect(loop, key).toBe(false);
      expect(preview, key).toBeGreaterThan(0);
      expect(preview, key).toBeLessThan(1);
    }
    if (loop) continue;
    const first = poses[0]!, last = poses.at(-1)!;
    const reach = Math.max(...poses.map((pose) => apart(pose, first, true)));
    const still = stillPosition({ loop: false, preview }) * (poses.length - 1);
    const shown = poses[Math.round(still)]!;
    // Reduced motion shows this pose alone, so it cannot be the start or a step on the way back to it.
    // A named pose only has to be a clear step in: a long demo can travel much further later on.
    const clear = preview === undefined ? 0.4 * reach : Math.min(0.15, 0.4 * reach);
    if (apart(shown, first, true) < clear) wrong.push(key + ' shows its starting pose');
    // Without a preview the last pose is the point of the demo, and it has to come to rest there.
    if (preview === undefined && apart(poses.at(-2)!, last) > 0.012) wrong.push(key + ' stops mid-movement');
  }
  expect(wrong).toEqual([]);
});

// Demos that used to repeat their setup, or came back out of the hold before stopping.
test.each([
  'flexed arm hang', 'hanging tuck hold', 'hanging l-sit', 'front lever', 'back lever', 'human flag', 'ring l-sit',
  'triceps dip hold on dip bars', 'triceps dip hold on bench', 'copenhagen plank', 'trx side plank',
  'side plank leg lift hold', 'reverse plank', 'reverse tabletop hold', 'six inch hold', 'bench hollow hold',
  'dead bug hold', 'boat pose', 'v-sit', 'plow pose', 'supported shoulderstand', 'reclined butterfly', 'fish pose',
])('%s sets up, then holds the finished position', (key) => {
  const { loop, poses } = load(key);
  expect(loop).toBe(false);
  const last = poses.at(-1)!;
  const away = poses.map((pose) => apart(pose, last));
  expect(Math.max(...away)).toBeGreaterThan(0.1);
  // At least 0.3 seconds at rest, with no return towards the setup on the way.
  expect(Math.max(...away.slice(-7))).toBeLessThan(0.01);
  expect(away[0]).toBeGreaterThan(0.6 * Math.max(...away));
});

test('the levers, planche and flag finish with a straight body at the right angle', () => {
  const end = (key: string) => {
    const pose = load(key).poses.at(-1)!;
    const middle = (name: string) => pose[name + '1']!.at.clone().lerp(pose[name + '-1']!.at, 0.5);
    return { shoulders: middle('arm'), hips: middle('thigh'), ankles: middle('foot'), hands: middle('hand') };
  };
  for (const key of ['front lever', 'back lever', 'planche']) {
    const { shoulders, hips, ankles, hands } = end(key);
    expect(Math.abs(shoulders.y - hips.y), key).toBeLessThan(0.05);
    expect(Math.abs(hips.y - ankles.y), key).toBeLessThan(0.05);
    // Straight legs, rather than a tuck at the same height.
    expect(hips.distanceTo(ankles), key).toBeGreaterThan(0.78);
    if (key === 'planche') expect(hands.y).toBeLessThan(shoulders.y - 0.3);
    else expect(hands.y, key).toBeGreaterThan(shoulders.y + 0.3);
  }
  const flag = end('human flag');
  expect(Math.abs(flag.shoulders.y - flag.ankles.y)).toBeLessThan(0.2);
  expect(flag.hips.distanceTo(flag.ankles)).toBeGreaterThan(0.78);
});

test('the landmine overhead hold finishes with a long arm well above the head', () => {
  const pose = load('landmine single-arm overhead hold').poses.at(-1)!;
  const side = pose['hand1']!.at.y > pose['hand-1']!.at.y ? '1' : '-1';
  const [shoulder, elbow, hand] = ['arm', 'forearm', 'hand'].map((name) => pose[name + side]!.at) as [Vector3, Vector3, Vector3];
  expect(hand.y - pose.head!.at.y).toBeGreaterThan(0.25);
  expect(shoulder.clone().sub(elbow).angleTo(hand.clone().sub(elbow)) * 180 / Math.PI).toBeGreaterThan(155);
});

// A joint that covers far more ground in one 50 ms sample than in the samples on
// either side has jumped. Hard contacts and leg drive in these lifts and jumps are quick too.
const EXPLOSIVE = new Set([
  'double kettlebell dead split snatch', 'single arm clean and press', 'double kettlebell clean and press', 'bounds',
  'jump squats', 'kettlebell swing clean', 'double kettlebell dead clean', 'box jump', 'jump rope',
  'double kettlebell swing snatch', 'burpee broad jump', 'broad jump',
  // Plyometrics, where the feet or hands strike and leave the floor within a sample or two.
  'alternating box push-off', 'backward skip', 'box jump to leap', 'box skip', 'cone hops', 'depth drop',
  'depth jump', 'depth jump to box', 'depth jump to lateral sprint', 'depth jump with half turn',
  'diagonal bound', 'double-leg butt kick jump', 'drop jump', 'dumbbell box push-off',
  'dumbbell split squat jump', 'dumbbell squat jump', 'fast skip', 'front-to-back line hop', 'heavy bag thrust',
  'hurdle hops', 'lateral bound and stick', 'lateral box jump', 'lateral box push-off', 'lateral cone hops',
  'lateral skip', 'medicine ball backward overhead throw', 'medicine ball chest pass to sprint',
  'medicine ball overhead throw', 'medicine ball plyo push-up', 'medicine ball three-point chest pass',
  'pike jump', 'pogo jump', 'power skip for distance', 'power skip for height', 'rebound box jump',
  'repeated vertical jumps', 'seated box jump', 'side hop to sprint', 'side-to-side box push-off',
  'single-leg box push-off', 'single-leg butt kick jump', 'single-leg cone hops', 'single-leg hop',
  'single-leg hop and stick', 'single-leg jump and reach', 'single-leg lateral hop',
  'single-leg lateral hurdle hops', 'single-leg lateral line hop', 'single-leg pogo jump',
  'single-leg stair hops', 'single-leg tuck jump', 'squat box jump', 'stair jumps', 'trap bar jump',
  'wall sprint drill', 'zigzag hurdle hops',
]);

test('joints move continuously through every demo', () => {
  const jumps: string[] = [];
  for (const key of Object.keys(demos)) {
    const { loop, poses } = load(key);
    const steps = loop ? poses.length : poses.length - 1;
    const limit = EXPLOSIVE.has(key) ? 5 : 2.75;
    for (const { name } of joints) {
      const turns: number[] = [], moves: number[] = [];
      for (let i = 0; i < steps; i++) {
        const a = poses[i]![name]!, b = poses[(i + 1) % poses.length]![name]!;
        turns.push(a.turn.angleTo(b.turn) * 180 / Math.PI);
        moves.push(a.at.distanceTo(b.at) * 1000);
      }
      for (const [unit, sizes, floor, least] of [['°', turns, 3, 10], [' mm', moves, 8, 25]] as const) {
        const near = (i: number) => (loop ? sizes[(i + steps) % steps]! : sizes[i] ?? 0);
        for (const [i, size] of sizes.entries()) {
          if (size > least && size > limit * Math.max(near(i - 1), near(i + 1), floor)) {
            jumps.push(`${key}: ${name} jumps ${size.toFixed()}${unit} after sample ${i}`);
          }
        }
      }
    }
  }
  expect(jumps).toEqual([]);
});
