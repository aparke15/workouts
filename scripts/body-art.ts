/*
 * Draws the body map's figures (see src/ui/components/BodyMap.tsx). The artwork is our own: each
 * shape is a short list of control points below.
 *
 *   node scripts/body-art.ts                  writes src/ui/bodyPaths.ts
 *   node scripts/body-art.ts --sheet out.png  also renders the component in four themes, to look at
 *   node scripts/body-art.ts --debug out.png  one large figure with ids, tap areas and tap points
 *
 * Points are [distance from the middle, y] on a grid 100 wide and 200 tall. A shape is the smooth
 * closed curve (quadratic B-spline) pulled toward its points, so it sits a little inside them;
 * repeating a point makes a corner. Only one side is drawn: a `pair` is mirrored by the component,
 * and a `middle` shape is drawn across the middle from its right half, top to bottom.
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { chromium } from '@playwright/test';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { createServer } from 'vite';

type Pt = [number, number];
type View = 'front' | 'back';
interface Shape {
  id: string;
  views: View[];
  muscle?: string;
  kind: 'pair' | 'middle';
  points: Pt[];
}

const both: View[] = ['front', 'back'];
const pair = (id: string, views: View[], muscle: string | undefined, points: Pt[]): Shape => ({ id, views, muscle, kind: 'pair', points });
const middle = (id: string, views: View[], muscle: string | undefined, points: Pt[]): Shape => ({ id, views, muscle, kind: 'middle', points });

const SHAPES: Shape[] = [
  // The body under everything, and the head. Like the shin, they're no muscle of ours.
  middle('body', both, undefined, [
    [4.5, 20], [4.8, 28.5], [9.5, 31], [17, 32.8], [24, 34], [28.4, 40.5], [28.2, 54], [28.6, 66], [30, 74], [33, 82], [33, 92], [31.8, 102], [32, 107],
    [34.5, 113], [34.3, 121], [31, 127], [27.6, 122], [27, 113], [28, 106], [25.6, 94], [23.8, 83], [22.6, 73], [20.8, 62], [20, 52], [18.8, 46], [18.8, 60], [16.2, 72], [14, 82],
    [17, 92], [20, 102], [21, 115], [19.5, 130], [15.5, 143], [15.3, 150], [17.2, 160], [15.8, 173], [11.8, 184], [11.6, 189],
    [15, 194], [14, 198], [6.5, 198], [5.2, 193], [6.4, 186], [4.4, 173], [3.4, 160], [4.8, 148], [2.6, 132], [1, 116], [0.6, 106],
  ]),
  middle('head', both, undefined, [[2.6, 3.4], [7, 4.6], [8.8, 12], [7, 20.5], [2.8, 26.4]]),

  // Front
  pair('chest', ['front'], 'chest', [[0.8, 38], [0.8, 38], [8, 36], [15.5, 36.5], [19.4, 45], [17.6, 53], [10, 58.5], [0.8, 55.5], [0.8, 55.5]]),
  pair('traps-front', ['front'], 'traps', [[4.8, 26], [8.4, 31.6], [16.4, 33.4], [13.5, 35.2], [4.4, 35.8], [2.8, 34]]),
  pair('delt-front', ['front'], 'front delts', [[14.8, 35], [19.6, 33], [22.2, 33.6], [23.4, 42], [23.8, 55], [21.2, 49.5], [19.4, 40.5]]),
  pair('delt-side', ['front'], 'side delts', [[22, 32.8], [27, 34.6], [28.9, 45], [25.4, 59.5], [24.4, 50], [24.4, 41]]),
  pair('biceps', ['front'], 'biceps', [[20.6, 50.5], [24.6, 60], [27.6, 52.5], [28.4, 63], [28, 72.5], [24, 75], [22, 65]]),
  pair('forearm-front', ['front'], 'forearms', [[23.8, 76], [28.5, 73.5], [32.2, 82], [32.2, 92], [31.2, 105], [28.6, 105], [26.2, 93], [24.2, 83]]),
  pair('abs-1', ['front'], 'abs', [[0.7, 58], [0.7, 58], [7.5, 59.5], [8, 67], [0.7, 67.5], [0.7, 67.5]]),
  pair('abs-2', ['front'], 'abs', [[0.7, 68.5], [0.7, 68.5], [8, 68], [8, 76.5], [0.7, 77], [0.7, 77]]),
  pair('abs-3', ['front'], 'abs', [[0.7, 78], [0.7, 78], [8, 77.5], [7.8, 86], [0.7, 86.5], [0.7, 86.5]]),
  pair('abs-4', ['front'], 'abs', [[0.7, 87.5], [0.7, 87.5], [8.2, 86.5], [6.5, 97], [0.7, 106], [0.7, 106]]),
  pair('obliques', ['front'], 'obliques', [[9, 61], [13.5, 58.5], [18.8, 51], [18.4, 62], [15.2, 73], [13.6, 83], [15.8, 92.5], [10.5, 97], [8.8, 88], [8.8, 74]]),
  pair('quads-outer', ['front'], 'quads', [[7.5, 101], [12.6, 96.5], [17, 103], [19.8, 117], [18.8, 130], [15, 144], [11.2, 142], [11, 125], [9, 112]]),
  pair('quads-inner', ['front'], 'quads', [[9, 118], [10.6, 130], [10.8, 144], [7.5, 147], [4.6, 140], [5.6, 129]]),
  pair('adductors', ['front'], 'adductors', [[1.2, 106], [6, 101], [8.8, 115], [5.6, 127], [4, 137], [2.2, 122]]),
  pair('hip-front', ['front'], 'abductors', [[14.6, 94.5], [17.2, 92], [20, 102], [21, 119], [18, 106]]),
  pair('calves-front', ['front'], 'calves', [[4.6, 150], [7.4, 153], [7.4, 167], [7, 181], [4.6, 173], [3.2, 161]]),
  pair('shin', ['front'], undefined, [[8.6, 153], [14.4, 149], [17.2, 160], [15.6, 173], [10.8, 186], [8.4, 180], [8.8, 166]]),

  // Back
  middle('traps', ['back'], 'traps', [[3.4, 25], [4.4, 30.8], [15, 33.4], [17.6, 37.5], [9, 43], [5, 57], [0.8, 70]]),
  pair('shoulder-blade', ['back'], 'upper back', [[10, 43.8], [17.4, 38.8], [20, 47], [15, 53.5], [6.4, 58.5]]),
  pair('delt-rear', ['back'], 'rear delts', [[17, 35.4], [21, 33], [26.6, 34.6], [28.8, 45], [25.4, 57], [21.4, 49], [20, 41]]),
  pair('triceps', ['back'], 'triceps', [[20.6, 49.5], [24.6, 59], [27.6, 52], [28.6, 63], [28.4, 72.5], [24.4, 75], [22, 65]]),
  pair('forearm-back', ['back'], 'forearms', [[23.8, 76], [28.5, 73.5], [32.2, 82], [32.2, 92], [31.2, 105], [28.6, 105], [26.2, 93], [24.2, 83]]),
  pair('lats', ['back'], 'lats', [[6, 60.5], [14.5, 55], [19, 49], [18.2, 61], [15.2, 73], [13.2, 82], [7, 85], [2, 78], [2.4, 70]]),
  pair('lower-back', ['back'], 'lower back', [[0.7, 73], [0.7, 73], [2.4, 81], [7, 86.5], [13.4, 83.5], [14.5, 90], [8, 94], [0.7, 101], [0.7, 101]]),
  pair('glute-medius', ['back'], 'abductors', [[7.5, 95.5], [15.2, 90], [18.4, 97], [20, 107], [14, 102]]),
  pair('glutes', ['back'], 'glutes', [[0.7, 102], [5, 96], [12, 101], [19, 107], [20, 117], [12, 122.5], [3, 121.5], [0.7, 116]]),
  pair('adductors-back', ['back'], 'adductors', [[0.8, 122.5], [5.2, 122.5], [5, 131], [3.4, 140], [1.8, 130]]),
  pair('hamstrings-outer', ['back'], 'hamstrings', [[10.6, 123], [20.4, 116.5], [19.6, 130], [15.6, 143], [13.8, 151], [11, 140]]),
  pair('hamstrings-inner', ['back'], 'hamstrings', [[5.6, 124], [9.8, 123.5], [10.2, 139], [7.6, 151], [5.2, 147], [4.4, 138]]),
  pair('calves-outer', ['back'], 'calves', [[10.8, 151], [14.6, 149], [17, 160], [15.6, 173], [12, 180], [10.4, 168]]),
  pair('calves-inner', ['back'], 'calves', [[9.8, 151], [5.6, 149], [3.6, 160], [4.8, 173], [8.6, 182], [9.8, 168]]),
];

// ---------- geometry ----------

/** The control points on the 0-100 grid, closed. */
const onGrid = (s: Shape): Pt[] => {
  const right = s.points.map(([x, y]): Pt => [50 + x, y]);
  return s.kind === 'pair' ? right : [...right, ...right.map(([x, y]): Pt => [100 - x, y]).reverse()];
};

const num = (n: number) => String(Math.round(n * 10) / 10);
const mid = (a: Pt, b: Pt): Pt => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];

/** Through the middle of each pair of points, bent toward the point between. */
function path(pts: Pt[]): string {
  const at = (i: number) => pts[i % pts.length]!;
  const xy = (p: Pt) => `${num(p[0])} ${num(p[1])}`;
  return `M${xy(mid(at(0), at(1)))}${pts.map((_, i) => `Q${xy(at(i + 1))} ${xy(mid(at(i + 1), at(i + 2)))}`).join('')}Z`;
}

/** The same curve as a fine polygon. */
function flatten(pts: Pt[]): Pt[] {
  const at = (i: number) => pts[i % pts.length]!;
  return pts.flatMap((_, i) => {
    const [a, c, b] = [mid(at(i), at(i + 1)), at(i + 1), mid(at(i + 1), at(i + 2))];
    return Array.from({ length: 8 }, (_, k): Pt => {
      const t = k / 8;
      const f = (j: 0 | 1) => (1 - t) ** 2 * a[j] + 2 * t * (1 - t) * c[j] + t ** 2 * b[j];
      return [f(0), f(1)];
    });
  });
}

const area = (poly: Pt[]) => Math.abs(poly.reduce((s, [x, y], i) => s + x * poly[(i + 1) % poly.length]![1] - poly[(i + 1) % poly.length]![0] * y, 0)) / 2;

function inside([x, y]: Pt, poly: Pt[]): boolean {
  let hit = false;
  poly.forEach(([x1, y1], i) => {
    const [x2, y2] = poly[(i + 1) % poly.length]!;
    if (y1 > y !== y2 > y && x < ((x2 - x1) * (y - y1)) / (y2 - y1) + x1) hit = !hit;
  });
  return hit;
}

/** The point farthest from the shape's edge: where a tap is sure to land in it. */
function deepest(poly: Pt[]): Pt {
  let best: Pt = poly[0]!;
  let depth = -1;
  for (let x = 0; x <= 100; x += 0.5) {
    for (let y = 0; y <= 200; y += 0.5) {
      if (!inside([x, y], poly)) continue;
      const d = Math.min(...poly.map(([a, b]) => Math.hypot(a - x, b - y)));
      if (d > depth) [best, depth] = [[x, y], d];
    }
  }
  return best;
}

// ---------- the file ----------

const drawn = SHAPES.map((s) => {
  const poly = flatten(onGrid(s));
  return { ...s, d: path(onGrid(s)), size: area(poly), at: deepest(poly) };
});
/** Biggest first, so the smallest is on top where tap areas overlap. */
const muscles = drawn.filter((s) => s.muscle).sort((a, b) => b.size - a.size);
const of = (id: string) => drawn.find((s) => s.id === id)!.d;

const file = `/* Written by scripts/body-art.ts, which has the artwork: change it there. */
import type { Drawn } from '../domain/bodyMap';

export interface BodyShape {
  id: string;
  view: 'front' | 'back';
  muscle: Drawn;
  /** On a 100 by 200 grid. */
  d: string;
  /** Drawn for one side: the other is its mirror image. */
  pair: boolean;
  /** A point well inside the shape. */
  at: readonly [number, number];
}

/** The parts with no muscle: the same on both views, but for the (mirrored) shin on the front. */
export const BODY = '${of('body')}';
export const HEAD = '${of('head')}';
export const SHIN = '${of('shin')}';

/** Biggest first: drawn in this order, the smallest wins where tap areas overlap. */
export const SHAPES: readonly BodyShape[] = [
${muscles.map((s) => `  { id: '${s.id}', view: '${s.views[0]}', muscle: '${s.muscle}', pair: ${s.kind === 'pair'}, at: [${s.at.map(num).join(', ')}], d: '${s.d}' },`).join('\n')}
];
`;
writeFileSync(new URL('../src/ui/bodyPaths.ts', import.meta.url), file);
console.log(`${muscles.length} muscle shapes, ${drawn.reduce((n, s) => n + s.d.length, 0)} bytes of paths`);

// ---------- looking at it ----------

/** The app's own component, as HTML, so the sheet shows what ships. */
async function component() {
  const server = await createServer({ configFile: false, root: fileURLToPath(new URL('..', import.meta.url)), server: { middlewareMode: true }, appType: 'custom', optimizeDeps: { noDiscovery: true }, logLevel: 'error' });
  const { BodyMap } = await server.ssrLoadModule('/src/ui/components/BodyMap.tsx');
  const { DRAWN, setBand } = await server.ssrLoadModule('/src/domain/bodyMap.ts');
  await server.close();
  return (sets: (muscle: string, i: number) => number): string => {
    const heat = (DRAWN as string[]).map((muscle, i) => ({ muscle, sets: sets(muscle, i), band: setBand(sets(muscle, i)), exercises: [] }));
    return renderToStaticMarkup(createElement(BodyMap, { heat, label: '' }));
  };
}

/** Ids, 10px tap strokes and tap points, to lay over a view. */
const marks = (view: View) =>
  `<svg viewBox="0 0 100 200" class="marks">${muscles
    .filter((s) => s.views[0] === view)
    .map((s) => `<path d="${s.d}" fill="none" stroke="red" stroke-opacity=".25" stroke-width="10"/><circle cx="${s.at[0]}" cy="${s.at[1]}" r=".8" fill="red"/><text x="${s.at[0] + 1}" y="${s.at[1]}" font-size="2.6" fill="var(--color-ink)">${s.id}</text>`)
    .join('')}</svg>`;

async function render(out: string, debug: boolean) {
  const css = readFileSync(new URL('../src/index.css', import.meta.url), 'utf8');
  const tokens = (id: string) => (id === 'midnight' ? /@theme \{([^}]*)\}/ : new RegExp(`:root\\[data-theme='${id}'\\] \\{([^}]*)\\}`)).exec(css)![1]!;
  const draw = await component();
  const mixed = (i: number) => [0, 2, 6, 12][(i * 7 + 1) % 4]!;
  const states: [string, (m: string, i: number) => number][] = [
    ['no sets', () => 0],
    ['a push day', (m) => ({ chest: 12, 'front delts': 6, 'side delts': 2, triceps: 6, abs: 2 })[m] ?? 0],
    ['mixed', (_, i) => mixed(i)],
    ['everything', () => 12],
  ];
  const section = (theme: string, cards: string) => `<section style="${tokens(theme).replace(/"/g, "'")}">${cards}</section>`;
  const card = (title: string, body: string) => `<div class="card"><p>${title}</p>${body}</div>`;
  const body = debug
    ? section('midnight', card('tap areas', draw((_, i) => mixed(i)) + marks('front') + marks('back')))
    : ['midnight', 'paper', 'wheat', 'daylight'].map((t) => section(t, states.map(([n, sets]) => card(`${t}, ${n}`, draw(sets))).join(''))).join('');
  const width = debug ? 700 : 150;
  // Only the layout: the colors are the component's own.
  const html = `<style>body{margin:0;font:12px sans-serif}section{display:flex;gap:12px;padding:12px;background:var(--color-base)}p{margin:0 0 8px}
    .card{position:relative;background:var(--color-panel);border:1px solid var(--color-line);border-radius:16px;padding:16px;color:var(--color-dim);text-align:center}
    [role=img]{display:grid;grid-template-columns:${width}px ${width}px;gap:8px}[role=img] svg{width:${width}px;height:${width * 2}px;display:block}
    [role=img]+div{display:flex;justify-content:center;gap:12px;margin-top:12px}[role=img]+div svg{width:16px;height:16px}[role=img]+div span{display:flex;gap:6px}
    .marks{position:absolute;top:38px;left:16px;width:${width}px;height:${width * 2}px}.marks path{vector-effect:non-scaling-stroke}.marks+.marks{left:${24 + width}px}</style>${body}`;
  const browser = await chromium.launch();
  const page = await browser.newPage({ deviceScaleFactor: debug ? 1 : 2, viewport: { width: 1480, height: 900 } });
  await page.setContent(html);
  await page.screenshot({ path: out, fullPage: true });
  await browser.close();
}

const [mode, out] = process.argv.slice(2);
if (mode && out) await render(out, mode === '--debug');
