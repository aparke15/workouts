// Run with Node after export_webgl.py. Check the decoded, quantized tracks at
// every sample and halfway to the next one, including the loop boundary.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { inflateSync } from 'node:zlib';
import { Object3D, Quaternion, Vector3 } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import rig from '../../src/data/howtos/rig.json' with { type: 'json' };

const media = name => readFileSync(new URL('../../public/exercise-media/' + name, import.meta.url));
const body = Uint8Array.from(media(rig.mannequin)).buffer;
const point = (object, x = 0, y = 0, z = 0) => object.localToWorld(new Vector3(x, y, z));
const near = (a, b, tolerance = 0.001) => assert(Math.abs(a - b) < tolerance, `${a} vs ${b}`);

async function check(name, inspect) {
  const track = JSON.parse(inflateSync(media(rig.demos[name].track)));
  const { scene } = await new GLTFLoader().parseAsync(body, '');
  const bone = key => scene.getObjectByName(key);
  const parts = track.attachments.map(({ prop, joint, offset, rotation }) => {
    const part = new Object3D();
    part.position.fromArray(offset);
    if (rotation) part.quaternion.fromArray(rotation).normalize();
    (joint ? bone(joint) : scene).add(part);
    return { prop, joint, part };
  });
  const get = (id, joint) => parts.find(p => p.prop === id && p.joint === joint).part;
  assert(track.root.every(p => p.every((v, i) => v === track.root[0][i])), 'hips lifted');
  bone('pelvis').position.addScaledVector(new Vector3(...track.root[0]), 0.0001);
  const channel = Object.entries(track.rotations).map(([key, values]) =>
    [bone(key), values.map(q => new Quaternion(...q).normalize())]);
  const n = track.root.length;
  for (let i = 0; i < n; i++) {
    for (const t of [0, 0.5]) {
      for (const [joint, q] of channel) {
        const next = q[(i + 1) % n];
        assert(q[i].angleTo(next) < 0.15, name + ' joint jump at ' + i);
        joint.quaternion.slerpQuaternions(q[i], next, t);
      }
      for (const side of [-1, 1]) {
        const knee = point(bone('shin' + side));
        const foot = bone('foot' + side);
        inspect({ get, side, knee, foot, start: i === 0, peak: i === n / 2 });
      }
    }
  }
  console.log(name, n, 'samples + midpoints passed');
}

await check('leg press', ({ get, side, foot, start, peak }) => {
  const sled = get('press-sled', 'foot1');
  // Even the free foot must stay planted on the same spot, heel through toe.
  for (const z of [-0.07, 0.18]) {
    const sole = sled.worldToLocal(point(foot, 0, -0.09, z));
    near(sole.x, side * 0.214);
    near(sole.y, -0.09);
    near(sole.z, z);
  }
  const center = point(sled);
  near(center.y - center.z, 0.36); // 45 degree guides
  if (start) assert(center.z > 0.56);
  if (peak) assert(center.z < 0.39);
});

for (const curl of [false, true]) {
  await check(curl ? 'leg curl' : 'leg extension', ({ get, knee, foot, start, peak }) => {
    const lever = get('knee-arm', 'shin1');
    const pivot = point(lever);
    near(pivot.y, knee.y);
    near(pivot.z, knee.z);
    // In the neutral ankle frame +Z is the front of the shin.
    const roller = foot.worldToLocal(point(lever, knee.x, -0.354));
    near(roller.z, curl ? -0.097 : 0.087);
    assert(roller.y > 0.06 && roller.y < 0.09);
    if (start || peak) assert.equal(point(foot).y < knee.y - 0.3, curl ? peak : start);
    if (curl) assert(point(get('knee-arm'), 0, -0.354).y > knee.y);
  });
}

for (const outward of [true, false]) {
  await check(outward ? 'abduction machine' : 'adduction machine', ({ get, side, knee, foot, start, peak }) => {
    const pad = get('hip-pad', 'thigh' + side);
    near(point(pad).distanceTo(knee), 0);
    const face = point(pad, 0.058);
    near(foot.worldToLocal(face).x * side, outward ? 0.058 : -0.058);
    near(pad.worldToLocal(point(foot, 0, -0.09)).y, -0.507);
    if (!outward) {
      const edge = side * point(pad, 0.108).x;
      assert(edge > -0.001, 'pads crossed');
      if (peak) near(edge, 0);
    }
    if (start || peak) assert.equal(side * knee.x > 0.32, outward ? peak : start);
  });
}
