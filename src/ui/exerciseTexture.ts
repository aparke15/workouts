import charts from '../data/howtos/charts.json';
import { exerciseContours, TILE_SIZE as size } from './exerciseContours';

// Cache the theme-independent paths in the lazy viewer chunk. Wrap the back
// seam explicitly so each chart has a continuous fill and a single outline.
function makePaths() {
  return exerciseContours().map(({ id, chart, points, muscle }) => {
    const path = new Path2D();
    for (const shift of [-1, 0, 1]) {
      path.moveTo(points[0]![0] + shift, points[0]![1] + charts[chart].row);
      for (const [u, v] of points) path.lineTo(u + shift, v + charts[chart].row);
      path.closePath();
    }
    // The exercise mesh has a separate anterior shin outline. Only toe
    // raises use it, even though the catalog groups lower-leg work together.
    return { path, muscle: id === 'shin' ? 'tibialis anterior' : muscle, stroke: charts[chart].stroke };
  });
}

let paths: ReturnType<typeof makePaths> | undefined;

export function paintAtlas(canvas: HTMLCanvasElement, muscles: string[], workingSide?: -1 | 1, bilateral?: string[]) {
  const css = getComputedStyle(document.documentElement);
  const token = (key: string) => css.getPropertyValue('--color-' + key).trim();
  const accent = css.getPropertyValue('--accent').trim() || token('hit');
  const base = token('raised'), rim = token('faint'), line = token('line'), panel = token('panel');
  canvas.width = size;
  canvas.height = size * 3;
  const ctx = canvas.getContext('2d')!;
  ctx.scale(size, size);
  ctx.fillStyle = base;
  ctx.fillRect(0, 0, 1, 3);
  ctx.lineJoin = 'round';
  paths ??= makePaths();
  for (const { path, muscle, stroke } of paths) {
    const active = muscle && muscles.includes(muscle);
    const oneSide = active && workingSide && !bilateral?.includes(muscle);
    ctx.lineWidth = stroke;
    ctx.fillStyle = active && !oneSide ? accent : line;
    ctx.strokeStyle = active && !oneSide ? panel : rim;
    ctx.fill(path);
    if (oneSide) {
      // Left and right limbs share UVs. Mark the fill in the otherwise
      // unused alpha channel, leaving the neutral drawing intact. The
      // shader applies the accent only to the side doing the work.
      ctx.save();
      ctx.globalCompositeOperation = 'destination-out';
      ctx.globalAlpha = 0.5;
      ctx.fill(path);
      ctx.restore();
    }
    ctx.stroke(path);
  }
  return { base, rim, line, accent };
}
