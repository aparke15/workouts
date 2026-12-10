import { readFileSync } from 'node:fs';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';
import { BAND_OPACITY, DRAWN, type Band, type Heat } from '../../domain/bodyMap';
import { SHAPES } from '../bodyPaths';
import { BodyMap, MuscleCloseUp } from './BodyMap';

/** A path's shades wherever it's drawn: the accent's opacity, and what it's outlined in. */
const shades = (html: string, d: string) =>
  [...html.matchAll(/<path ([^>]*)>/g)]
    .map((m) => m[1]!)
    .filter((p) => p.includes(`d="${d}"`) && p.includes('fill="var(--color-hit)"'))
    .map((p) => ({ opacity: Number(/fill-opacity="([^"]*)"/.exec(p)![1]), stroke: /stroke="([^"]*)"/.exec(p)![1] }));

describe('BodyMap', () => {
  it.each([0, 1, 2, 3] as Band[])('paints every shape of a muscle in band %s, on both sides of the body', (band) => {
    for (const muscle of DRAWN) {
      const heat = DRAWN.map((m): Heat => ({ muscle: m, sets: 0, band: m === muscle ? band : 0, exercises: [] }));
      const html = renderToStaticMarkup(createElement(BodyMap, { heat, label: 'body map' }));
      for (const s of SHAPES) {
        const b = s.muscle === muscle ? band : 0;
        const painted = { opacity: BAND_OPACITY[b], stroke: b ? 'var(--color-panel)' : 'var(--color-dim)' };
        // The forearms are the same curve front and back.
        const times = SHAPES.filter((x) => x.d === s.d).reduce((n, x) => n + (x.pair ? 2 : 1), 0);
        expect(shades(html, s.d), `${s.id}, ${muscle} in band ${band}`).toEqual(Array(times).fill(painted));
      }
    }
  });

  it('is one labelled image', () => {
    const html = renderToStaticMarkup(createElement(BodyMap, { heat: [], label: 'body map, this week' }));
    expect(html).toContain('role="img" aria-label="body map, this week"');
    for (const svg of html.match(/<svg [^>]*>/g)!) expect(svg).toContain('aria-hidden="true"');
  });

  it('uses theme colors only', () => {
    expect(readFileSync(new URL('./BodyMap.tsx', import.meta.url), 'utf8')).not.toMatch(/#[0-9a-f]{3}|rgba?\(|hsla?\(/i);
  });
});

describe('MuscleCloseUp', () => {
  it.each(DRAWN)('shows %s, and only that, with its shapes in frame', (muscle) => {
    const html = renderToStaticMarkup(createElement(MuscleCloseUp, { muscle }));
    const [x, y, w, h] = /viewBox="([^"]*)"/.exec(html)![1]!.split(' ').map(Number) as [number, number, number, number];
    const shown = SHAPES.filter((s) => shades(html, s.d).some((p) => p.opacity === 1));
    expect(shown.length).toBeGreaterThan(0);
    for (const s of shown) {
      expect(s.muscle).toBe(muscle);
      expect(s.at[0] > x && s.at[0] < x + w && s.at[1] > y && s.at[1] < y + h, s.id).toBe(true);
    }
  });
});
