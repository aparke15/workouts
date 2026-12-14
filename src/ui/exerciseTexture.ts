import { SHAPES } from './bodyPaths';

// Match figure.unwrap and atlas.py. Each limb shares a chart with its mirror.
// Front paths straddle u=.5, rear paths wrap across the u=0/1 seam.
const charts = {
  trunk: { row: 0, top: 24, bottom: 106, stroke: 0.0043 },
  arm: { row: 1, top: 31, bottom: 106, stroke: 0.0085 },
  leg: { row: 2, top: 90, bottom: 190, stroke: 0.0062 },
};
type Chart = keyof typeof charts;
const unit = (n: number) => Math.min(1, Math.max(0, n));

function chartFor(id: string): Chart {
  if (/^(delt-|biceps|triceps|forearm-)/.test(id)) return 'arm';
  if (/^(adductors|quads-|hip-front|hamstrings-|glute|calves-)/.test(id)) return 'leg';
  return 'trunk';
}

function longitude(chart: Chart, x: number, y: number) {
  if (chart === 'arm') {
    const center = y < 74 ? Math.min(25, 21.5 + (y - 34) * 0.14) : 27.1 + (y - 74) * 0.108;
    return (x - center) * (y < 74 ? 0.255 : 0.3);
  }
  if (chart === 'leg') return (x - 10) * (0.145 + 0.055 * unit((y - 119) / 28));
  const radius = 20 - 4.7 * unit((y - 52) / 26);
  return Math.asin(Math.min(0.99, Math.max(-0.99, x / radius)));
}

// Sample the quadratic artwork before the nonlinear cylindrical projection.
function contour(d: string, chart: Chart, back: boolean, side: number) {
  const { top, bottom } = charts[chart];
  const path = new Path2D();
  const coords = d.slice(1, -1).split('Q').map((part) => part.split(' ').map(Number));
  let [x, y] = coords[0]!;
  for (const [cx, cy, endX, endY] of coords.slice(1)) {
    for (let step = 0; step < 16; step++) {
      const t = step / 16;
      const sample = (a: number, b: number, c: number) => (1 - t) ** 2 * a + 2 * t * (1 - t) * b + t * t * c;
      const u = sample(x!, cx!, endX!) - 50;
      let v = sample(y!, cy!, endY!);
      const angle = side * longitude(chart, u, v);
      // The leg chart takes over at 1.015 m (trunk row 91). Fit the
      // lower abdomen and lumbar contours above that join.
      if (chart === 'trunk' && v > 57) v = 57 + (v - 57) * 0.62;
      if (back && chart === 'leg') v -= 12 * Math.max(0, Math.min((v - 90) / 32, (150 - v) / 28));
      path.lineTo(0.5 + (back ? Math.PI - angle : angle) / (2 * Math.PI), (v - top) / (bottom - top));
    }
    x = endX;
    y = endY;
  }
  path.closePath();
  return path;
}

export function paintAtlas(canvas: HTMLCanvasElement, muscles: string[]) {
  const css = getComputedStyle(document.documentElement);
  const token = (key: string) => css.getPropertyValue('--color-' + key).trim();
  const accent = css.getPropertyValue('--accent').trim() || token('hit');
  const size = 768;
  canvas.width = size;
  canvas.height = size * 3;
  const ctx = canvas.getContext('2d')!;
  ctx.scale(size, size);
  ctx.fillStyle = token('raised');
  ctx.fillRect(0, 0, 1, 3);
  const shapes = [...SHAPES];
  const active = (shape: typeof shapes[number]) => muscles.includes(shape.muscle);
  for (const shape of shapes.sort((a, b) => Number(active(a)) - Number(active(b)))) {
    const chart = chartFor(shape.id);
    const { row, stroke } = charts[chart];
    ctx.save();
    ctx.translate(0, row);
    ctx.beginPath();
    ctx.rect(0, 0, 1, 1);
    ctx.clip();
    ctx.lineWidth = stroke;
    ctx.lineJoin = 'round';
    ctx.fillStyle = active(shape) ? accent : token('line');
    ctx.strokeStyle = active(shape) ? token('panel') : token('faint');
    for (const side of chart === 'trunk' && shape.pair ? [1, -1] : [1]) {
      const path = contour(shape.d, chart, shape.view === 'back', side);
      for (const shift of [-1, 0, 1]) {
        ctx.save();
        ctx.translate(shift, 0);
        ctx.fill(path);
        ctx.stroke(path);
        ctx.restore();
      }
    }
    ctx.restore();
  }
}
