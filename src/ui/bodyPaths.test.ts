import { describe, expect, it } from 'vitest';
import { DRAWN } from '../domain/bodyMap';
import { BODY, HEAD, SHAPES, SHIN } from './bodyPaths';

const coords = (d: string) => [...d.matchAll(/(-?[\d.]+) (-?[\d.]+)/g)].map((m): [number, number] => [Number(m[1]), Number(m[2])]);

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

  it('stays small', () => {
    expect([BODY, HEAD, SHIN, ...SHAPES.map((s) => s.d)].join('').length).toBeLessThanOrEqual(6500);
  });
});
