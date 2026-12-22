import { readFileSync } from 'node:fs';
import { Box3, CylinderGeometry, Mesh, Vector3 } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { afterEach, expect, test, vi } from 'vitest';
import rig from '../data/howtos/rig.json';
import { loadDemo } from './exerciseViewer';

function media(file: string) {
  return Uint8Array.from(readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url))).buffer;
}

afterEach(() => vi.unstubAllGlobals());

function load(key: keyof typeof rig.demos) {
  // Sample the real GLBs without a renderer. Canvas painting happens later, in theme().
  vi.stubGlobal('document', { createElement: () => ({}) });
  const entry = rig.demos[key];
  const props = Object.fromEntries(entry.props.map((name) => [name, media(rig.props[name as keyof typeof rig.props].file)]));
  return loadDemo(media(rig.mannequin), media(entry.track), props);
}

test.each(['goblet squat', 'step-up', 'dip', 'chin-up'] as const)(
  '%s shows opposing muscle groups together in profile', async (key) => {
    const demo = await load(key);
    try {
      expect(demo.views.standing).toBe('side');
      expect(demo.views.yaw('side')).toBe((key === 'step-up' ? -1 : 1) * Math.PI / 2);
    } finally {
      demo.dispose();
    }
  },
);

test.each(['pull-up', 'pull-up negatives', 'chin-up', 'scapular pull ups', 'dead hang', 'hanging leg raise'] as const)(
  '%s keeps both elbows visible between the posts in the starting view', async (key) => {
    const demo = await load(key);
    try {
      const angle = demo.views.yaw('3/4');
      const across = new Vector3(Math.cos(angle), 0, -Math.sin(angle));
      const station = demo.model.getObjectByName('pull-up-bar') as Mesh;
      const positions = station.geometry.getAttribute('position');
      // Ignore the feet and the horizontal rail. Project the inner edge of each upright.
      const posts = Array.from({ length: positions.count }, (_, i) =>
        station.localToWorld(new Vector3().fromBufferAttribute(positions, i)))
        .filter((p) => p.y > 0.1 && p.z < -0.3).map((p) => p.dot(across));
      const left = Math.max(...posts.filter((x) => x < 0)), right = Math.min(...posts.filter((x) => x > 0));
      expect(Number.isFinite(right - left)).toBe(true);
      const elbows = [-1, 1].map((side) => demo.model.getObjectByName('forearm' + side)!);
      let clearance = Infinity;
      for (let ms = 0; ms <= demo.duration; ms += 25) {
        demo.pose(ms / demo.duration);
        for (const elbow of elbows) {
          const x = elbow.getWorldPosition(new Vector3()).dot(across);
          clearance = Math.min(clearance, x - left, right - x);
        }
      }
      // Leave space for the skin around the joint and a visible gap.
      expect(clearance).toBeGreaterThan(0.07);
    } finally {
      demo.dispose();
    }
  },
);

test('single-arm plank shows the moving arm from behind and the standing obliques from in front', async () => {
  const demo = await load('single-arm plank');
  try {
    expect(demo.views.yaw('3/4')).toBeGreaterThan(Math.PI / 2);
    expect(demo.views.standing).toBe('3/4');
    expect(demo.views.yaw('3/4', true)).toBe(Math.PI / 4);
  } finally {
    demo.dispose();
  }
});

test.each(['banded push-up', 'donkey kick', 'glute bridge march', 'rope climb', 'battle ropes'] as const)(
  '%s keeps a round, untwisted cross-section when the rope or band changes direction', async (key) => {
    const demo = await load(key);
    try {
      const cords: CylinderGeometry[] = [];
      demo.model.traverse(item => {
        if (item instanceof Mesh && item.geometry instanceof CylinderGeometry && item.geometry.parameters.openEnded) {
          cords.push(item.geometry);
        }
      });
      expect(cords.length).toBeGreaterThan(0);
      const normal = new Vector3(), prev = new Vector3();
      let worst = 0, alignment = 1;
      for (let ms = 0; ms <= demo.duration; ms += 25) {
        demo.pose(ms / demo.duration);
        for (const mesh of cords) {
          const normals = mesh.getAttribute('normal');
          const stride = mesh.parameters.radialSegments + 1;
          for (let i = 0; i < normals.count; i++) {
            normal.fromBufferAttribute(normals, i);
            worst = Math.max(worst, Math.abs(normal.lengthSq() - 1));
            if (i >= stride) alignment = Math.min(alignment, normal.dot(prev.fromBufferAttribute(normals, i - stride)));
          }
        }
      }
      expect(worst).toBeLessThan(1e-5);
      expect(alignment).toBeGreaterThan(0);
    } finally {
      demo.dispose();
    }
  },
);

test.each(['cable crunch', 'dumbbell row', 'rowing machine', 'dead hang', 'plank', 'bird-dog', 'single-arm plank'] as const)(
  '%s muscle view hides all equipment and preserves the original pose', async (key) => {
    const demo = await load(key);
    try {
      function snapshot() {
        demo.model.updateMatrixWorld(true);
        const result: number[][] = [];
        demo.model.traverseVisible(node => result.push(node.matrixWorld.toArray()));
        return result;
      }
      demo.pose(0.435);
      const before = snapshot();
      demo.pose(0.435, true);
      const visible = snapshot();
      // Only the figure, its joints and the contact patch are visible.
      expect(visible).toHaveLength(1 + 17 + 2);
      expect(demo.model.getObjectByName('head')!.getWorldPosition(new Vector3()).y).toBeGreaterThan(1.5);
      demo.pose(0.435);
      expect(snapshot()).toEqual(before);
    } finally {
      demo.dispose();
    }
  },
);

// Read the node names from the exported clip so changing the order of static meshes is harmless.
async function animated(demo: Awaited<ReturnType<typeof load>>, prop: keyof typeof rig.props, property: string) {
  const source = await new GLTFLoader().parseAsync(media(rig.props[prop].file), '');
  return source.animations[0]!.tracks.filter((track) => track.name.endsWith('.' + property))
    .map((track) => demo.model.getObjectByName(track.name.split('.')[0]!)!);
}

test('seeking and wrapping drive the rope and the athlete on the same clock', async () => {
  const demo = await load('jump rope');
  try {
    const pivot = demo.model.getObjectByName('ropeAxle')!;
    const sample = (t: number) => {
      demo.pose(t);
      demo.model.updateMatrixWorld();
      const bounds = new Box3().setFromObject(pivot, true);
      const ankle = demo.model.getObjectByName('foot1')!.getWorldPosition(new Vector3());
      const grip = demo.model.getObjectByName('hand1')!.localToWorld(new Vector3(0.006, -0.085, 0.003));
      // Grip at 333 mm along the axle, on the same small orbit as the handles.
      expect(grip.distanceTo(pivot.localToWorld(new Vector3(0.333, -0.024, 0)))).toBeLessThan(0.002);
      return { bounds, ankle };
    };
    const start = sample(0);
    expect(start.bounds.min.y).toBeGreaterThan(0);
    expect(start.bounds.min.y).toBeLessThan(0.02);
    expect(start.ankle.y).toBeGreaterThan(0.15);
    const top = sample(0.5);
    expect(top.bounds.max.y).toBeGreaterThan(1.9);
    expect(top.ankle.y).toBeLessThan(0.11);
    // Scrub backwards, seek to exactly 100%, then advance through the seam.
    expect(sample(0.25).bounds.min.z).toBeLessThan(-0.8);
    expect(sample(1)).toEqual(start);
    for (const t of [0.999, 0.001]) {
      const near = sample(t);
      expect(near.ankle.distanceTo(start.ankle)).toBeLessThan(0.002);
      expect(near.bounds.min.distanceTo(start.bounds.min)).toBeLessThan(0.01);
    }
  } finally {
    demo.dispose();
  }
});

for (const { key, prop, height, travel, drop } of [
  { key: 'treadmill', prop: 'running-deck', height: 0.14, travel: 1.44, drop: 0 },
  { key: 'stair climber', prop: 'stepmill', height: 0.56, travel: 0.68, drop: 0.372 },
] as const) {
  test(key + ' moves the support surface on forward and backward seeks', async () => {
    const demo = await load(key);
    try {
      const parts = await animated(demo, prop, 'position');
      demo.pose(0);
      const start = parts.map((part) => part.position.clone());
      // Follow one marker or tread in the working section, away from the hidden return.
      const item = parts.find(({ position: p }) => Math.abs(p.y - height) < 0.001 && p.z > 0 && p.z < 0.25)!;
      const origin = item.position.clone();
      for (const phase of [0.25, 0.0625]) {
        demo.pose(phase);
        expect(item.position.z).toBeCloseTo(origin.z - travel * phase, 5);
        expect(item.position.y).toBeCloseTo(origin.y - drop * phase, 5);
      }
      // Identical parts exchange places at the seam. Compare occupied positions, not identities.
      for (const phase of [0.99999, 1]) {
        demo.pose(phase);
        for (const point of start) {
          expect(Math.min(...parts.map(({ position }) => point.distanceTo(position)))).toBeLessThan(0.001);
        }
      }
    } finally {
      demo.dispose();
    }
  });
}

test('the rowing chain scales to the grip on the drive, recovery and backward seeks', async () => {
  const demo = await load('rowing machine');
  try {
    const [chain] = await animated(demo, 'rowing-erg', 'scale');
    const hand = (side: number) => demo.model.getObjectByName('hand' + side)!
      .localToWorld(new Vector3(side * 0.006, -0.085, 0.003));
    const spine = demo.model.getObjectByName('spine')!;
    const shoulders = () => [-1, 1].map((side) =>
      spine.worldToLocal(demo.model.getObjectByName('arm' + side)!.getWorldPosition(new Vector3())).z);
    demo.pose(0);
    const catchPosition = shoulders();
    for (const phase of [0, 1 / 3, 0.81, 0.15, 0.999, 1]) {
      demo.pose(phase);
      const tip = chain!.localToWorld(new Vector3(0, 0, -1));
      expect(tip.distanceTo(hand(-1).lerp(hand(1), 0.5))).toBeLessThan(0.004);
      if (phase === 1 / 3) {
        for (const [i, z] of shoulders().entries()) expect(catchPosition[i]! - z).toBeGreaterThan(0.025);
      }
    }
  } finally {
    demo.dispose();
  }
});

test('both elliptical grips stay aligned with the rocking handles between keys', async () => {
  const demo = await load('elliptical');
  try {
    const pivots = await animated(demo, 'cross-trainer', 'quaternion');
    for (const side of [-1, 1]) {
      const pivot = pivots.find((node) => node.position.x * side > 0.25)!;
      const hand = demo.model.getObjectByName('hand' + side)!;
      for (let ms = 0; ms <= demo.duration; ms += 25) {
        demo.pose(ms / demo.duration);
        const grip = hand.localToWorld(new Vector3(side * 0.006, -0.085, 0.003));
        const handle = pivot.localToWorld(new Vector3(0, 0.546, 0));
        expect(grip.distanceTo(handle)).toBeLessThan(0.004);
        const shaft = new Vector3(0, 1, 0).transformDirection(pivot.matrixWorld);
        const throughFist = new Vector3(1, 0, 0).transformDirection(hand.matrixWorld);
        expect(Math.abs(throughFist.dot(shaft))).toBeGreaterThan(0.99);
      }
    }
  } finally {
    demo.dispose();
  }
});
