import charts from '../data/howtos/charts.json' with { type: 'json' };
import { SHAPES, SHIN, type BodyShape } from './bodyPaths.ts';

type Point = [number, number];
type Chart = keyof typeof charts;
type Fit = (x: number, y: number) => Point;
export const TILE_SIZE = 768;

// Read the control polygon of the quadratic B-spline from scripts/body-art.ts.
// Fit the controls first, then smooth. A discontinuity (e.g. switching from
// upper arm to forearm at one y) must never cut through the painted curve.
function controls(d: string): Point[] {
  const points = d.split('Q').slice(1).map((segment): Point => {
    const [x, y] = segment.split(' ').map(Number);
    return [x! - 50, y!];
  });
  points.unshift(points.pop()!);
  return points;
}

function smooth(points: Point[]) {
  const result: Point[] = [];
  for (const [i, b] of points.entries()) {
    const a = points.at(i - 1)!;
    const c = points[(i + 1) % points.length]!;
    for (let step = 0; step < 16; step++) {
      const t = step / 16;
      const before = (1 - t) ** 2 / 2, after = t * t / 2;
      const sample = (j: 0 | 1) => before * a[j] + (1 - before - after) * b[j] + after * c[j];
      result.push([sample(0), sample(1)]);
    }
  }
  return result;
}

// Convert the body map's grid to degrees around the local cross-section
// (positive towards the outside) and height in mm on the standing figure.
// The shoulders, elbows, hips and knees are at 1490, 1170, 923 and 510.
const abdomen: Fit = (x, y) => [x * 3.25, 1340 - (y - 58) * 6.25];
const trunk: Record<string, Fit> = {
  chest: (x, y) => [x * 2.96, 1500 - (y - 36) * 7.35 + Math.max(0, x - 12) * 4.8],
  'abs-1': abdomen, 'abs-2': abdomen, 'abs-3': abdomen,
  'abs-4': (x, y) => abdomen(x, y - Math.max(0, y - 100) * 0.65),
  obliques: (x, y) => [x * 3.45 + Math.max(0, x - 9) * (y - 53) * 0.15, 1340 - (y - 53) * 6.35],
  'shoulder-blade': (x, y) => [x * 2.91, 1482 - (y - 39) * 7.95],
  lats: (x, y) => [x * (2.9 + Math.min(1, Math.max(0, y - 54) / 12) * 1.8), 1390 - (y - 49) * 6.87],
  'lower-back': (x, y) => [x * 3.45, 1216 - (y - 73) * 6.4 - Math.max(0, x - 4) * 1.25],
};
const arm: Record<string, Fit> = {
  'delt-front': (x, y) => [(x - 18.7) * 8.55 + (y - 36) * 0.39, 1533 - (y - 33) * 8.7],
  'delt-side': (x, y) => [(x - 19.5) * 14.3 - Math.max(0, 27 - x) * 6.15 * Math.min(1, (y - 32) / 6),
    1535 - (y - 33) * 8.1],
  'delt-rear': (x, y) => [(x - 21.1) * 6.4 + (y - 35) * 0.4, 1531 - (y - 33) * 7.65],
  biceps: (x, y) => [(x - 24.9) * 18.5 + Math.max(0, 60 - y) * Math.max(0, 24 - x) * 1.8,
    y <= 60 ? 1397 - (x - 21) * 10 : 1345 - (y - 60) * 11.6],
  triceps: (x, y) => [(x - 24.5) * 20 + Math.max(0, 56 - y) * 5, 1374 - (y - 50) * 7.65],
  'forearm-front': (x, y) => [(x - 27.55 - (y - 75) * 0.08) * 16.75, 1163 - (y - 74) * 8.3],
  'forearm-back': (x, y) => [(x - 27.55 - (y - 75) * 0.048) * 17, 1157 - (y - 74) * 8.2],
};
const leg: Record<string, Fit> = {
  'hip-front': (x, y) => [(x - 10.1) * 8.05, 1010 - (y - 92) * 5.55],
  'glute-medius': (x, y) => [(x - 7.4) * 7.9, 1020 - (y - 90) * 6.8],
  glutes: (x, y) => [(x - 10.6) * 8.3, 981 - (y - 96) * 6.65],
  'quads-outer': (x, y) => [(x - 3.55) * 5.35 - Math.max(0, y - 124) * 1.1, 917 - (y - 97) * 8.05],
  'quads-inner': (x, y) => [(x - 12) * 8.2, 776 - (y - 118) * 8.1],
  adductors: (x, y) => [(x - 13.5) * 6.15, 924 - (y - 101) * 7.05],
  'adductors-back': (x, y) => [(x - 13.5) * 6.05, 792 - (y - 122) * 11.6],
  'hamstrings-outer': (x, y) => [(x - 10) * 8.35, 826 - (y - 117) * 8.95],
  'hamstrings-inner': (x, y) => [(x - 10.4) * 8.55, 791 - (y - 124) * 10.1],
  'calves-inner': (x, y) => [(x - 10.1) * 11, 493 - (y - 150) * 9.7],
  'calves-outer': (x, y) => [(x - 10.1) * 12, 491 - (y - 150) * 8.9],
  'calves-front': (x, y) => [(x - 11.4) * 12.2, 480 - (y - 150) * 10.7],
  shin: (x, y) => [(x - 8.4) * 9 - (y - 157) * 0.85, 484 - (y - 150) * 9.85],
};

// The two flat views meet over each shoulder. Join them from the nape
// over the ridge to the clavicle and down the back alongside the spine.
function trapezius(back: string, front: string): Point[] {
  const half = controls(back).filter(([x]) => x > 0);
  const collar = controls(front);
  const clavicle: Point[] = [[0, 29], [1, 29], [5, 14], [4, 12], [3, 9], [2, 0]];
  const right: Point[] = [
    [177, 1657],
    ...half.slice(0, 2).map(([x, y]): Point => [180 - x * 8, 1660 - (y - 25) * 5.85]),
    ...clavicle.map(([i, lift]): Point => {
      const [x, y] = collar[i]!;
      return [6 + x * 3 + Math.max(0, 32 - y) * 7 + Math.max(0, x - 13) * 2.1 + Math.max(0, 9 - x) * 1.05,
        1516 + (36 - y) * 9 + (x - 5) * 1.05 + lift];
    }),
    [74, 1555], [102, 1555], [112, 1546],
    ...half.slice(2).map(([x, y]): Point => [180 - x * 2.94 - Math.max(0, 37.5 - y) * 4.2,
      1541 - (y - 33.4) * 8.45 - Math.max(0, 37.5 - y) * 1.15]),
    [178.8, 1278], [178.85, 1525], [178, 1620],
  ];
  return right;
}

export interface Contour {
  id: string;
  muscle?: BodyShape['muscle'];
  chart: Chart;
  points: Point[];
}

export function exerciseContours(): Contour[] {
  const result: Contour[] = [];
  function add(id: string, muscle: Contour['muscle'], chart: Chart, controls: Point[]) {
    const { top, bottom } = charts[chart];
    const points = smooth(controls).map(([a, z]): Point => [0.5 + a / 360, (top - z) / (top - bottom)]);
    result.push({ id, muscle, chart, points });
  }
  for (const shape of [...SHAPES, { id: 'shin', d: SHIN, view: 'front', muscle: undefined }]) {
    const { id, muscle, d, view } = shape;
    if (id === 'traps-front') continue;
    if (id === 'traps') {
      const right = trapezius(d, SHAPES.find(s => s.id === 'traps-front')!.d);
      add(id, muscle, 'trunk', right);
      add(id, muscle, 'trunk', right.map(([a, z]) => [360 - a, z]));
      continue;
    }
    const chart = arm[id] ? 'arm' : leg[id] ? 'leg' : 'trunk';
    const fit = (arm[id] ?? leg[id] ?? trunk[id])!;
    if (id === 'forearm-front') {
      // Brachioradialis starts on the outer upper arm, crosses the elbow,
      // then tapers down the thumb side of the forearm.
      add('forearm-side', muscle, chart, controls(d).map(([x, y]) =>
        [90 + (x - 27.5 - (y - 75) * 0.11) * 5.6 - 0.023 * (y - 80) ** 2,
          1176 - (y - 74) * 7.85 + Math.max(0, 82 - y) * 8.8]));
    }
    if (id === 'quads-outer') {
      // In profile, distinguish rectus femoris from the lateral sweep of
      // vastus lateralis. Both keep the same body-map shape and highlight.
      add('quads-center', muscle, chart, controls(d).map(([x, y]) =>
        [(x - 13.6) * 4.05 + (y - 120) * 0.16, 961 - (y - 97) * 8.65]));
    }
    // Both limbs read the same tile. Only the torso needs explicit mirrors.
    for (const side of chart === 'trunk' ? [1, -1] : [1]) {
      add(id, muscle, chart, controls(d).map(([x, y]) => {
        const [angle, z] = fit(x, y);
        return [view === 'back' ? 180 - side * angle : side * angle, z];
      }));
    }
  }
  return result;
}
