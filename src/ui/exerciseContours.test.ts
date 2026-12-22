import { readFileSync } from 'node:fs';
import { Triangle, Vector3, type SkinnedMesh } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { expect, test } from 'vitest';
import charts from '../data/howtos/charts.json';
import rig from '../data/howtos/rig.json';
import { DRAWN } from '../domain/bodyMap';
import { SHAPES } from './bodyPaths';
import { exerciseContours, TILE_SIZE as size } from './exerciseContours';

const contours = exerciseContours();

test('the skin covers every body-map region, including the outer forearm, central quad and neutral shin', () => {
  const regions = new Set(contours.map(({ muscle }) => muscle).filter(Boolean));
  expect([...regions].sort()).toEqual([...DRAWN].sort());
  for (const { id, muscle } of SHAPES) {
    const pieces = contours.filter(c => c.id === (id === 'traps-front' ? 'traps' : id));
    expect(pieces.length, id).toBe(pieces[0]?.chart === 'trunk' ? 2 : 1);
    expect(pieces.every(c => c.muscle === muscle), id).toBe(true);
  }
  expect(contours).toContainEqual(expect.objectContaining({ id: 'forearm-side', muscle: 'forearms' }));
  expect(contours).toContainEqual(expect.objectContaining({ id: 'quads-center', muscle: 'quads' }));
  expect(contours).toContainEqual(expect.objectContaining({ id: 'shin', muscle: undefined }));
});

test('the outer forearm crosses the elbow on its way to the thumb side of the wrist', () => {
  const outer = contours.find(c => c.id === 'forearm-side')!;
  const { top, bottom } = charts.arm;
  const heights = outer.points.map(([, v]) => top - v * (top - bottom));
  expect(Math.max(...heights)).toBeGreaterThan(1170 + 35);
  expect(Math.min(...heights)).toBeLessThan(890 + 60);
  for (const [u] of outer.points) {
    const angle = (u - 0.5) * 360;
    expect(angle).toBeGreaterThan(45);
    expect(angle).toBeLessThan(135);
  }
});

type Point = [number, number];
const pixel = (x: number, y: number) => y * size + (x + size) % size;

// Scan at texel centres. Work in unwrapped coordinates until the last step
// so an outline crossing the back seam gets the same test as a front one.
function fill(points: Point[], paint: (index: number) => void) {
  const rows = points.map(p => p[1]);
  const end = Math.max(...rows);
  for (let y = Math.floor(Math.min(...rows)); y + 0.5 < end; y++) {
    const hits: number[] = [];
    let [a, b] = points.at(-1)!;
    for (const [x, z] of points) {
      if ((b > y + 0.5) !== (z > y + 0.5)) hits.push(a + (x - a) * (y + 0.5 - b) / (z - b));
      a = x;
      b = z;
    }
    hits.sort((a, b) => a - b);
    for (let i = 0; i < hits.length; i += 2) {
      for (let x = Math.ceil(hits[i]! - 0.5); x + 0.5 < hits[i + 1]!; x++) paint(pixel(x, y));
    }
  }
}

function stroke(points: Point[], radius: number, paint: (index: number) => void) {
  let [a, b] = points.at(-1)!;
  for (const [c, d] of points) {
    const dx = c - a, dy = d - b;
    for (let y = Math.floor(Math.min(b, d) - radius); y < Math.max(b, d) + radius; y++) {
      for (let x = Math.floor(Math.min(a, c) - radius); x < Math.max(a, c) + radius; x++) {
        const u = x + 0.5 - a, v = y + 0.5 - b;
        const t = Math.max(0, Math.min(1, (dx * u + dy * v) / (dx * dx + dy * dy || 1)));
        if ((u - t * dx) ** 2 + (v - t * dy) ** 2 <= radius ** 2) paint(pixel(x, y));
      }
    }
    a = c;
    b = d;
  }
}

test('every fill and its full outline land on the exported skin without crossing another muscle', async () => {
  const data = readFileSync(new URL('../../public/exercise-media/' + rig.mannequin, import.meta.url));
  const { scene } = await new GLTFLoader().parseAsync(new Uint8Array(data).buffer, '');
  const mesh = scene.getObjectByName('Athlete') as SkinnedMesh;
  const position = mesh.geometry.getAttribute('position'), uv = mesh.geometry.getAttribute('uv');
  const indices = mesh.geometry.index!;
  const weight = mesh.geometry.getAttribute('skinWeight'), joint = mesh.geometry.getAttribute('skinIndex');
  const pelvis = mesh.skeleton.bones.findIndex(b => b.name === 'pelvis');
  let seam = 0;
  for (let i = 0; i < position.count; i++) {
    const height = 2 * position.getY(i);
    if (position.getX(i) === 0 && height > 0.82 && height < 1.015) {
      expect(joint.getX(i), 'the welded hip seam moved with one thigh').toBe(pelvis);
      expect(weight.getX(i)).toBe(1);
      seam++;
    }
  }
  expect(seam).toBeGreaterThan(10);
  const covered = new Uint8Array(size * size * 3);
  const ink = new Uint8Array(covered.length);
  const texel = (i: number): Point => [(uv.getX(i) + 0.5) * size, uv.getY(i) * size * 3];
  const point = (i: number) => new Vector3().fromBufferAttribute(position, i).multiplyScalar(2);
  const collar = [];
  for (let i = 0; i < indices.count; i += 3) {
    const face = [indices.getX(i), indices.getX(i + 1), indices.getX(i + 2)];
    const triangle = new Triangle(point(face[0]!), point(face[1]!), point(face[2]!));
    const center = triangle.getMidpoint(new Vector3());
    const side = center.x > 0 ? 1 : 2;
    const points = face.map(texel);
    fill(points, p => { covered[p] = covered[p]! | side; });
    if (center.y > 1.52 && center.y < 1.60 && Math.abs(center.x) > 0.08 && Math.abs(center.x) < 0.17) {
      const mid = (j: 0 | 1) => Math.floor(points.reduce((s, p) => s + p[j], 0) / 3);
      collar.push({ side, front: center.z > 0, area: triangle.getArea(), index: pixel(mid(0), mid(1)) });
    }
  }
  for (const [i, { id, points, chart }] of contours.entries()) {
    const { row, stroke: width } = charts[chart];
    const path = points.map(([u, v]): Point => [u * size, (v + row) * size]);
    const paint = (p: number) => {
      // The limb tiles must be usable on both sides. The torso is drawn once.
      if (chart === 'trunk' ? !covered[p] : covered[p] !== 3) throw new Error(id + ' clipped at texel ' + p);
      const other = ink[p]!;
      if (other && other !== i + 1) throw new Error(id + ' overlaps ' + contours[other - 1]!.id);
      ink[p] = i + 1;
    };
    fill(path, paint);
    stroke(path, width * size / 2, paint);
  }
  // A back-only diamond can satisfy all the UV checks while missing the
  // upper traps. Measure the actual painted shoulder area on all four faces.
  for (const side of [1, 2]) for (const front of [true, false]) {
    const area = collar.filter(t => t.side === side && t.front === front && contours[ink[t.index]! - 1]?.id === 'traps')
      .reduce((sum, t) => sum + t.area, 0);
    expect(area, 'trapezius coverage in square metres').toBeGreaterThan(0.001);
  }
});
