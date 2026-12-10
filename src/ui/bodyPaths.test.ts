import { describe, expect, it } from 'vitest';
import { DRAWN } from '../domain/bodyMap';
import { BODY, HEAD, SHAPES, SHIN } from './bodyPaths';

const coords = (d: string) => [...d.matchAll(/(-?[\d.]+) (-?[\d.]+)/g)].map((m): [number, number] => [Number(m[1]), Number(m[2])]);

/** The curve as a fine polygon. */
function outline(d: string): [number, number][] {
  const [start, ...rest] = coords(d);
  let from = start!;
  const out: [number, number][] = [];
  for (let i = 0; i < rest.length; i += 2) {
    const [c, to] = [rest[i]!, rest[i + 1]!];
    for (let t = 0; t < 1; t += 0.1) out.push([0, 1].map((k) => (1 - t) ** 2 * from[k]! + 2 * t * (1 - t) * c[k]! + t ** 2 * to[k]!) as [number, number]);
    from = to;
  }
  return out;
}
const edges = (poly: [number, number][]) => poly.map((p, i) => [p, poly[(i + 1) % poly.length]!] as const);
const area = (d: string) => Math.abs(edges(outline(d)).reduce((sum, [[x1, y1], [x2, y2]]) => sum + x1 * y2 - x2 * y1, 0)) / 2;
/** Whether a line going right from the point crosses the outline an odd number of times. */
const contains = (d: string, [x, y]: readonly [number, number]) =>
  edges(outline(d)).filter(([[x1, y1], [x2, y2]]) => y1 > y !== y2 > y && x < ((x2 - x1) * (y - y1)) / (y2 - y1) + x1).length % 2 === 1;

describe('body map artwork', () => {
  it('has a shape for every muscle on the map, each with its own id', () => {
    expect([...new Set(SHAPES.map((s) => s.muscle))].sort()).toEqual([...DRAWN].sort());
    expect(new Set(SHAPES.map((s) => s.id)).size).toBe(SHAPES.length);
  });

  it('is closed curves on the 100 by 200 grid', () => {
    for (const d of [BODY, HEAD, SHIN, ...SHAPES.map((s) => s.d)]) {
      expect(d).toMatch(/^M[\d.]+ [\d.]+(Q[\d.]+ [\d.]+ [\d.]+ [\d.]+)+Z$/);
      for (const [x, y] of coords(d)) {
        expect(x >= 0 && x <= 100, `x ${x}`).toBe(true);
        expect(y >= 0 && y <= 200, `y ${y}`).toBe(true);
      }
    }
  });

  it('keeps a mirrored shape on its own side, so it never overlaps its mirror image', () => {
    for (const s of SHAPES.filter((x) => x.pair)) for (const [x] of coords(s.d)) expect(x, s.id).toBeGreaterThan(50);
  });

  it("has each shape's point inside it", () => {
    for (const s of SHAPES) expect(contains(s.d, s.at), s.id).toBe(true);
  });

  it('draws the biggest first, so a small shape is never under a bigger one', () => {
    const sizes = SHAPES.map((s) => area(s.d));
    for (let i = 1; i < sizes.length; i++) expect(sizes[i]!, SHAPES[i]!.id).toBeLessThanOrEqual(sizes[i - 1]! + 0.5);
  });

  it('stays small', () => {
    expect([BODY, HEAD, SHIN, ...SHAPES.map((s) => s.d)].join('').length).toBeLessThanOrEqual(6500);
  });
});
