import { readFileSync } from 'node:fs';
import { inflateSync } from 'node:zlib';
import { Quaternion, Vector3 } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { expect, test } from 'vitest';
import rig from '../data/howtos/rig.json';
import { BUILT_IN, mainMuscles } from './library';

const keys = ['deadlift', 'hip thrust', 'glute bridge', 'glute hyperextension', 'calf raise'] as const;
const media = (file: string) => readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url));

interface Motion {
  loop?: boolean;
  muscles: string[];
  root: number[][];
  rotations: Record<string, number[][]>;
  attachments: { prop: string; joint?: string; offset: number[] }[];
}

// Evaluate the delivered joints in glTF metres. Include the wrap in the angular step check.
test.each(keys)('%s keeps its supports and grips through the full loop', async (key) => {
  const track: Motion = JSON.parse(inflateSync(media(rig.demos[key].track)).toString());
  expect(track.muscles).toEqual(mainMuscles(BUILT_IN.find((e) => e.name === key)!).sort());
  expect(track.loop).not.toBe(false);
  expect(track.root.at(-1)).toEqual(track.root[0]);
  const { scene } = await new GLTFLoader().parseAsync(Uint8Array.from(media(rig.mannequin)).buffer, '');
  const joint = (name: string) => scene.getObjectByName(name)!;
  const pelvis = joint('pelvis');
  const rest = pelvis.position.clone();
  const channels = Object.entries(track.rotations).map(([name, values]) => {
    const samples = values.map((q) => new Quaternion().fromArray(q).normalize());
    const steps = samples.map((q, i) => q.angleTo(samples[(i + 1) % samples.length]!));
    expect(Math.max(...steps), name).toBeLessThan(0.18);
    return { bone: joint(name), samples };
  });
  const point = (name: string, x = 0, y = 0, z = 0) => joint(name).localToWorld(new Vector3(x, y, z));
  function prop(name: string) {
    const { joint: bone, offset } = track.attachments.find((a) => a.prop === name)!;
    const center = new Vector3().fromArray(offset);
    return bone ? joint(bone).localToWorld(center) : center;
  }

  const frames = track.root.map((offset, i) => {
    pelvis.position.fromArray(offset).multiplyScalar(0.0001).add(rest);
    for (const { bone, samples } of channels) bone.quaternion.copy(samples[i]!);
    const hip = point('thigh1'), knee = point('shin1'), ankle = point('foot1');
    const bar = key === 'deadlift' || key === 'hip thrust' ? prop('barbell') : undefined;
    for (const side of [-1, 1]) {
      if (bar) {
        const grip = point('hand' + side, side * 0.006, -0.085, 0.003);
        expect(Math.hypot(grip.y - bar.y, grip.z - bar.z)).toBeLessThan(0.001);
      }
      if (key === 'calf raise') {
        // The sole plane is 90 mm below the ankle, tangent to the 85 mm crown.
        const center = prop('calf-block').add(new Vector3(0, 0.065, 0));
        const contact = joint('foot' + side).worldToLocal(center);
        expect(contact.y).toBeCloseTo(-0.175, 3);
        expect(contact.z).toBeGreaterThan(0.1);
        expect(contact.z).toBeLessThan(0.19);
      }
    }
    if (key === 'hip thrust') {
      expect(prop('foam-roller').distanceTo(bar!)).toBeLessThan(0.001);
      const edge = prop('bench').add(new Vector3(0, 0.44, 0.126));
      expect(point('spine', 0, 0.36, -0.127).distanceTo(edge)).toBeLessThan(0.001);
    }
    return {
      hip, knee, ankle, bar, shoulder: point('arm1'), heel: point('foot1', 0, -0.09, -0.07),
      soles: [-1, 1].flatMap((s) => [-0.07, 0.16].map((z) => point('foot' + s, 0, -0.09, z))),
    };
  });
  const start = frames[0]!, peak = frames[Math.floor(frames.length / 2)]!;
  if (key !== 'calf raise') {
    for (const frame of frames) {
      frame.soles.forEach((p, i) => expect(p.distanceTo(start.soles[i]!)).toBeLessThan(0.001));
    }
    if (key !== 'glute hyperextension') expect(start.heel.y).toBeCloseTo(0, 3);
  }
  if (key === 'deadlift') {
    expect(start.bar!.y).toBeCloseTo(0.205, 3);
    expect(peak.bar!.y).toBeGreaterThan(0.78);
    expect(peak.hip.y - start.hip.y).toBeGreaterThan(0.25);
    for (const { bar, ankle, knee, hip } of frames) {
      expect(bar!.y).toBeGreaterThan(0.204);
      // In profile the shaft stays just ahead of the working leg segment.
      const [a, b] = bar!.y <= knee.y ? [ankle, knee] : [knee, hip];
      const leg = a.clone().lerp(b, (bar!.y - a.y) / (b.y - a.y));
      expect(bar!.z - leg.z).toBeGreaterThan(0.05);
      expect(bar!.z - leg.z).toBeLessThan(0.15);
    }
  } else if (key === 'glute hyperextension') {
    expect(peak.shoulder.y).toBeLessThan(peak.hip.y - 0.45);
    for (const { hip } of frames) expect(hip.distanceTo(start.hip)).toBeLessThan(0.001);
  } else if (key === 'calf raise') {
    expect(peak.heel.y - start.heel.y).toBeGreaterThan(0.14);
  } else {
    expect(peak.hip.y - start.hip.y).toBeGreaterThan(0.18);
    expect(peak.knee.z).toBeCloseTo(peak.ankle.z, 1);
    if (key === 'hip thrust') expect(peak.hip.y).toBeCloseTo(peak.knee.y, 2);
    else expect(start.hip.y).toBeCloseTo(0.14, 2);
  }
});
