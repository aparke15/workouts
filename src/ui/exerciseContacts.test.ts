import { readFileSync } from 'node:fs';
import { Box3, Group, Line3, Mesh, SkinnedMesh, Triangle, Vector3 } from 'three';
import { afterEach, expect, test, vi } from 'vitest';
import rig from '../data/howtos/rig.json';
import { loadDemo } from './exerciseViewer';

const media = (file: string) => Uint8Array.from(readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url))).buffer;
afterEach(() => vi.unstubAllGlobals());

async function load(key: keyof typeof rig.demos) {
  // The real viewer does the interpolation. Painting the atlas needs a browser, posing does not.
  vi.stubGlobal('document', { createElement: () => ({}) });
  const entry = rig.demos[key];
  const props = Object.fromEntries(entry.props.map((name) => [name, media(rig.props[name as keyof typeof rig.props].file)]));
  return loadDemo(media(rig.mannequin), media(entry.track), props);
}

function triangles(mesh: Mesh) {
  const index = mesh.geometry.index!;
  const vertices = mesh.geometry.getAttribute('position');
  const point = (i: number) => mesh.localToWorld(new Vector3().fromBufferAttribute(vertices, index.getX(i)));
  return Array.from({ length: index.count / 3 }, (_, i) => new Triangle(point(3 * i), point(3 * i + 1), point(3 * i + 2)));
}

// Probe the rigid skin on either side of a bend, away from the blended joint
// crease. The viewer and Three's CPU skinning agree on single-bone vertices.
function rigidVertices(body: SkinnedMesh, name: string, select: (x: number, y: number) => boolean = () => true) {
  const position = body.geometry.getAttribute('position');
  const weights = body.geometry.getAttribute('skinWeight');
  const joints = body.geometry.getAttribute('skinIndex');
  const indices: number[] = [];
  for (let i = 0; i < position.count; i++) {
    if (weights.getX(i) === 1 && body.skeleton.bones[joints.getX(i)]!.name === name &&
        select(position.getX(i) * 2, position.getY(i) * 2)) indices.push(i);
  }
  expect(indices.length, name).toBeGreaterThan(0);
  return indices;
}

function patch(body: SkinnedMesh, name: string, select: (x: number, y: number) => boolean) {
  const indices = rigidVertices(body, name, select);
  const point = new Vector3();
  return (axis: Vector3) => indices.map((i) => body.getVertexPosition(i, point).dot(axis));
}

// A saddle edge can cross the middle of a face while all its vertices are clear.
// The triangles share their corner vectors so each vertex is transformed just once.
function rigidFaces(body: SkinnedMesh, limb: string) {
  const indices = [-1, 1].flatMap((s) => rigidVertices(body, limb + s));
  const vertices = indices.map((i) => ({ i, world: new Vector3(), local: new Vector3() }));
  const positions = new Map(vertices.map(({ i, local }) => [i, local]));
  const index = body.geometry.index!;
  const corner = (i: number) => positions.get(index.getX(i));
  const faces: Triangle[] = [];
  for (let i = 0; i < index.count; i += 3) {
    const a = corner(i), b = corner(i + 1), c = corner(i + 2);
    if (a && b && c) faces.push(new Triangle(a, b, c));
  }
  expect(faces.length).toBeGreaterThan(0);
  return { vertices, faces };
}

for (const [key, limb] of [['stair climber', 'forearm'], ['stationary bike', 'thigh']] as const) {
  test(key + ' keeps both ' + limb + 's clear of the frame', async () => {
    const demo = await load(key);
    try {
      const body = demo.model.getObjectByName('Athlete') as SkinnedMesh;
      const { vertices, faces } = rigidFaces(body, limb);
      demo.pose(0);
      demo.model.updateMatrixWorld();
      // Fixed parts sit in the frame's root group. Each fits a unit box
      // in its own coordinates, including the tilted post and saddle nose.
      const frame = demo.model.children.find((child) => child instanceof Group)!;
      const boxes = frame.children
        .filter((part): part is Mesh => part instanceof Mesh)
        .map((part) => ({ inverse: part.matrixWorld.clone().invert(), scale: part.scale, bounds: part.geometry.boundingBox! }));
      const point = new Vector3(), local = new Vector3();
      for (let ms = 0; ms <= demo.duration; ms += 25) {
        demo.pose(ms / demo.duration);
        demo.model.updateMatrixWorld();
        // The crossbars still pass through the middle of each fist.
        for (const side of [-1, 1]) {
          const hand = body.skeleton.getBoneByName('hand' + side)!;
          hand.localToWorld(point.set(side * 0.006, -0.085, 0.003));
          expect(boxes.some(({ inverse, scale }) => {
            local.copy(point).applyMatrix4(inverse);
            return (0.5 - Math.abs(local.x)) * scale.x > 0.04 && Math.hypot(local.y * scale.y, local.z * scale.z) < 0.004;
          })).toBe(true);
        }
        for (const { i, world } of vertices) body.getVertexPosition(i, world);
        for (const { inverse, bounds } of boxes) {
          for (const { local, world } of vertices) local.copy(world).applyMatrix4(inverse);
          // Keep isolated rigid vertices at the edge of blended faces covered too.
          const hit = vertices.some(({ local }) => bounds.containsPoint(local)) || faces.some((face) => bounds.intersectsTriangle(face));
          expect(hit, `${key} at ${ms} ms`).toBe(false);
        }
      }
    } finally {
      demo.dispose();
    }
  });
}

test('the rowing seat stays under the hips throughout the stroke', async () => {
  const demo = await load('rowing machine');
  try {
    const hips = demo.model.getObjectByName('pelvis')!;
    const seat = hips.children.find((child) => child instanceof Group)!;
    const pad = new Box3(), center = new Vector3();
    for (let ms = 0; ms <= demo.duration; ms += 25) {
      demo.pose(ms / demo.duration);
      hips.getWorldPosition(center);
      pad.setFromObject(seat);
      // The lowest seated skin is 99–103 mm below the pelvis joint over a stroke.
      expect(Math.abs(center.y - pad.max.y - 0.101)).toBeLessThan(0.003);
      expect(pad.containsPoint(center.setY(pad.max.y))).toBe(true);
    }
  } finally {
    demo.dispose();
  }
});

for (const key of [
  'burpees', 'pull-up', 'chin-up', 'pull-up negatives',
  'seated cable row', 'face pull', 'cable crunch', 'rowing machine', 'elliptical',
] as const) {
  test(key + ' keeps the two sides of each fold separate between keys', async () => {
    const demo = await load(key);
    try {
      const body = demo.model.getObjectByName('Athlete') as SkinnedMesh;
      const joint = (name: string) => body.skeleton.getBoneByName(name)!.getWorldPosition(new Vector3());
      const along = (start: string, end: string) => joint(end).sub(joint(start)).normalize();
      const gaps = [-1, 1].map((s) => {
        // Rest heights in rig.py put the hip at 0.923 m and the elbow at 1.17 m.
        const crouch = key === 'burpees';
        const upper = crouch ? patch(body, 'spine', (x, y) => s * x >= 0 && y > 1.073)
          : patch(body, 'arm' + s, (_, y) => y > 1.29);
        const lower = crouch ? patch(body, 'thigh' + s, (_, y) => y < 0.773)
          : patch(body, 'forearm' + s, (_, y) => y < 1.05);
        return () => {
          // Project the two patches onto the normal of the plane bisecting the fold.
          const axis = crouch ? along('spine', 'head').sub(along('thigh' + s, 'shin' + s))
            : along('forearm' + s, 'arm' + s).sub(along('forearm' + s, 'hand' + s));
          axis.normalize();
          return Math.min(...upper(axis)) - Math.max(...lower(axis));
        };
      });
      let closest = Infinity;
      for (let ms = 0; ms <= demo.duration; ms += 25) {
        demo.pose(ms / demo.duration);
        demo.model.updateMatrixWorld();
        for (const gap of gaps) closest = Math.min(closest, gap());
      }
      expect(closest).toBeGreaterThan(0);
    } finally {
      demo.dispose();
    }
  });
}

for (const key of ['front squat', 'glute hyperextension'] as const) {
  test(key + ' keeps the crossed arms clear throughout the movement', async () => {
    const demo = await load(key);
    try {
      const joint = (name: string) => demo.model.getObjectByName(name)!;
      const world = (name: string) => joint(name).getWorldPosition(new Vector3());
      const bench = key === 'glute hyperextension' ? triangles(joint('extension-bench') as Mesh) : [];
      const nearest = new Vector3();
      let gripClearance = Infinity, forearms = Infinity, support = Infinity;
      for (let ms = 0; ms < demo.duration; ms += 25) {
        demo.pose(ms / demo.duration);
        const arms = [-1, 1].map((side) => {
          const elbow = world('forearm' + side);
          const grip = joint('hand' + side).localToWorld(new Vector3(side * 0.006, -0.085, 0.003));
          expect(side * grip.x).toBeLessThan(0);
          if (key === 'front squat') {
            const aboveBar = elbow.y - world('barbell').y;
            expect(aboveBar).toBeGreaterThanOrEqual(0);
            expect(aboveBar).toBeLessThan(0.06);
          }
          return { grip, upper: new Line3(world('arm' + side), elbow), lower: new Line3(elbow, world('hand' + side)) };
        });
        for (const [i, arm] of arms.entries()) {
          const other = arms[1 - i]!;
          for (const segment of [other.upper, other.lower]) {
            const gap = segment.closestPointToPoint(arm.grip, true, nearest).distanceTo(arm.grip);
            gripClearance = Math.min(gripClearance, gap);
          }
          // Probe the forearm axis at intervals shorter than the narrowest support.
          for (let j = 0; j <= 12; j++) {
            const point = arm.lower.at(j / 12, new Vector3());
            forearms = Math.min(forearms, other.lower.closestPointToPoint(point, true, nearest).distanceTo(point));
            for (const face of bench) support = Math.min(support, face.closestPointToPoint(point, nearest).distanceTo(point));
          }
        }
      }
      // Allow space for the closed fist and the thickness of the two forearms.
      expect(gripClearance).toBeGreaterThan(0.10);
      expect(forearms).toBeGreaterThan(0.07);
      if (key === 'glute hyperextension') expect(support).toBeGreaterThan(0.055);
    } finally {
      demo.dispose();
    }
  });
}

test.each([
  'jump squats', 'hollow body hold', 'bird-dog', 'bird dog hold', 'inchworm',
  'downward dog to low lunge', '90/90 switch', 'plow pose', 'supported shoulderstand',
] as const)('%s shoes clear the floor between samples', async (key) => {
  const demo = await load(key);
  try {
    const body = demo.model.getObjectByName('Athlete') as SkinnedMesh;
    const joints = body.geometry.getAttribute('skinIndex');
    const weights = body.geometry.getAttribute('skinWeight');
    const shoes: number[] = [];
    for (let i = 0; i < joints.count; i++) {
      if (weights.getX(i) === 1 && body.skeleton.bones[joints.getX(i)]!.name.startsWith('foot')) shoes.push(i);
    }
    expect(shoes.length).toBeGreaterThan(0);
    let lowest = Infinity;
    const point = new Vector3();
    for (let ms = 0; ms <= demo.duration; ms += 25) {
      demo.pose(ms / demo.duration);
      demo.model.updateMatrixWorld();
      for (const i of shoes) lowest = Math.min(lowest, body.getVertexPosition(i, point).y);
    }
    expect(lowest).toBeGreaterThan(-0.003); // Same tolerance as squats_check.py.
  } finally {
    demo.dispose();
  }
});

test.each(['downward dog knee tuck', 'downward dog to knee drive', 'downward dog to low lunge'] as const)(
  '%s swings the raised knee under the hip while both palms stay planted', async (key) => {
    const demo = await load(key);
    try {
      const at = (name: string) => demo.model.getObjectByName(name)!.getWorldPosition(new Vector3());
      const knee = (phase: number) => {
        // The lunge uses the same drive in the first half of its outbound motion.
        demo.pose(phase * (key === 'downward dog to low lunge' ? 0.51 : 1));
        for (const side of [-1, 1]) {
          const palm = at('hand' + side);
          expect(palm.distanceTo(new Vector3(side * 0.244, 0.032, 0))).toBeLessThan(0.001);
        }
        return at('shin1').sub(at('thigh1'));
      };
      expect(knee(0.24).z).toBeLessThan(-0.35);
      expect(knee(0.36).y).toBeLessThan(-0.38);
      expect(knee(0.45).z).toBeGreaterThan(0.28);
    } finally {
      demo.dispose();
    }
  },
);

test('90/90 switch pivots over both heels and keeps the knees bent through centre', async () => {
  const demo = await load('90/90 switch');
  try {
    const joint = (name: string) => demo.model.getObjectByName(name)!;
    const at = (name: string) => joint(name).getWorldPosition(new Vector3());
    for (let ms = 0; ms <= demo.duration; ms += 25) {
      demo.pose(ms / demo.duration);
      for (const s of [-1, 1]) {
        const knee = at('shin' + s);
        const bend = at('thigh' + s).sub(knee).angleTo(at('foot' + s).sub(knee));
        expect(Math.abs(bend - Math.PI / 2)).toBeLessThan(3 * Math.PI / 180);
        // The heel rolls onto its edge. Its horizontal centre stays fixed.
        const heel = joint('foot' + s).localToWorld(new Vector3(-s * 0.00207, -0.055, -0.01284));
        expect(Math.hypot(heel.x - s * 0.494, heel.z - 0.436)).toBeLessThan(0.001);
      }
    }
  } finally {
    demo.dispose();
  }
});

test('the inchworm walks out on alternating hands and reaches a high plank', async () => {
  const demo = await load('inchworm');
  try {
    const at = (name: string) => demo.model.getObjectByName(name)!.getWorldPosition(new Vector3());
    const plants: number[] = [];
    for (let ms = 0.16 * demo.duration; ms < 0.48 * demo.duration; ms += 25) {
      demo.pose(ms / demo.duration);
      const left = at('hand-1').y, right = at('hand1').y;
      expect(Math.min(left, right)).toBeCloseTo(0.032, 2);
      if (Math.max(left, right) > 0.07) {
        const side = left < right ? -1 : 1;
        if (side !== plants.at(-1)) plants.push(side);
      }
    }
    expect(plants).toEqual([-1, 1, -1, 1, -1, 1, -1, 1]);
    demo.pose(0.5);
    for (const s of [-1, 1]) {
      expect(at('arm' + s).z).toBeCloseTo(at('hand' + s).z, 2);
      expect(at('arm' + s).y).toBeGreaterThan(0.62);
    }
  } finally {
    demo.dispose();
  }
});

test('hands open for floor work, keep the fingertips planted and close again for a barbell', async () => {
  for (const key of ['glute kickback', 'back squat'] as const) {
    const demo = await load(key);
    try {
      const body = demo.model.getObjectByName('Athlete') as SkinnedMesh;
      expect(body.geometry.morphAttributes).toEqual({});
      for (const side of [-1, 1]) {
        const bone = body.skeleton.getBoneByName('hand' + side)!;
        const hand = rigidVertices(body, bone.name);
        const point = new Vector3();
        let start: Vector3 | undefined;
        for (const progress of [0, 0.25, 0.5, 0.75, 1]) {
          demo.pose(progress);
          demo.model.updateMatrixWorld();
          const wrist = bone.getWorldPosition(new Vector3());
          const vertices = hand.map(i => body.getVertexPosition(i, point).clone());
          const length = Math.max(...vertices.map(v => v.distanceTo(wrist)));
          if (key === 'back squat') {
            expect(length).toBeLessThan(0.146);
            continue;
          }
          expect(length).toBeGreaterThan(0.174);
          const fingers = vertices.filter(v => v.distanceTo(wrist) > 0.15);
          expect(Math.min(...fingers.map(v => v.y))).toBeCloseTo(0, 2);
          expect(Math.min(...vertices.map(v => v.y))).toBeGreaterThan(-0.004);
          start ??= fingers[0]!.clone();
          expect(fingers[0]!.distanceTo(start)).toBeLessThan(0.0005);
        }
      }
    } finally {
      demo.dispose();
    }
  }
});
