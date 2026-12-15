import { readFileSync } from 'node:fs';
import { Line3, Mesh, SkinnedMesh, Triangle, Vector3 } from 'three';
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
function patch(body: SkinnedMesh, name: string, select: (x: number, y: number) => boolean) {
  const position = body.geometry.getAttribute('position');
  const weights = body.geometry.getAttribute('skinWeight');
  const joints = body.geometry.getAttribute('skinIndex');
  const indices: number[] = [];
  for (let i = 0; i < position.count; i++) {
    if (weights.getX(i) === 1 && body.skeleton.bones[joints.getX(i)]!.name === name &&
        select(position.getX(i) * 2, position.getY(i) * 2)) indices.push(i);
  }
  expect(indices.length, name).toBeGreaterThan(0);
  const point = new Vector3();
  return (axis: Vector3) => indices.map((i) => body.getVertexPosition(i, point).dot(axis));
}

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

test.each(['jump squats', 'hollow body hold'] as const)('%s shoes clear the floor between samples', async (key) => {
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
