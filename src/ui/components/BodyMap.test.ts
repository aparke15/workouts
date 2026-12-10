import { readFileSync } from 'node:fs';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';
import { BAND_OPACITY, DRAWN, type Band, type Drawn, type Heat } from '../../domain/bodyMap';
import { SHAPES } from '../bodyPaths';
import { BodyMap, MuscleCloseUp } from './BodyMap';

/** A path's shades wherever it's drawn: the accent's opacity, and what it's outlined in. */
const shades = (html: string, d: string) =>
  [...html.matchAll(/<path ([^>]*)>/g)]
    .map((m) => m[1]!)
    .filter((p) => p.includes(`d="${d}"`) && p.includes('fill="var(--color-hit)"'))
    .map((p) => ({ opacity: Number(/fill-opacity="([^"]*)"/.exec(p)![1]), stroke: /stroke="([^"]*)"/.exec(p)![1] }));

const props = { heat: [] as Heat[], picked: null as Drawn | null, onPick: () => {}, label: 'body map', readout: 'most: quads · 3 sets' };
const render = (over: Partial<typeof props> = {}) => renderToStaticMarkup(createElement(BodyMap, { ...props, ...over }));
const tags = (html: string, attr: string) => [...html.matchAll(/<path ([^>]*)>/g)].map((m) => m[1]!).filter((p) => p.includes(attr));
const dOf = (p: string) => /d="([^"]*)"/.exec(p)![1]!;
/** Shapes in paint order, front figure then back, a pair's mirror image after it. */
const expected = (view: 'front' | 'back') => SHAPES.filter((s) => s.view === view).flatMap((s) => (s.pair ? [s.d, s.d] : [s.d]));

describe('BodyMap', () => {
  it.each([0, 1, 2, 3] as Band[])('paints every shape of a muscle in band %s, on both sides of the body', (band) => {
    for (const muscle of DRAWN) {
      const heat = DRAWN.map((m): Heat => ({ muscle: m, sets: 0, band: m === muscle ? band : 0, exercises: [] }));
      const html = renderToStaticMarkup(createElement(BodyMap, { ...props, heat }));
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
    const html = renderToStaticMarkup(createElement(BodyMap, { ...props, heat: [], label: 'body map, this week' }));
    expect(html).toContain('role="img" aria-label="body map, this week"');
    for (const svg of html.match(/<svg [^>]*>/g)!) expect(svg).toContain('aria-hidden="true"');
  });

  it('has the readout outside the image, where a screen reader finds it', () => {
    const html = render({ readout: 'quads · 3 sets · dumbbell back squat' });
    const img = html.slice(html.indexOf('role="img"'));
    expect(html).toMatch(/<p aria-live="polite"[^>]*>quads · 3 sets · dumbbell back squat<\/p>/);
    expect(img).not.toContain('dumbbell back squat');
  });

  it('catches taps near every shape, the smallest on top, and above those, taps inside each', () => {
    const html = render();
    const hits = tags(html, 'data-pick=');
    const twice = (view: 'front' | 'back') => [...expected(view), ...expected(view)];
    expect(hits.map(dOf)).toEqual([...twice('front'), ...twice('back')]);
    for (const view of ['front', 'back'] as const) {
      const mine = tags(html.split('<svg ')[view === 'front' ? 1 : 2]!, 'data-pick=').map((h) => /pointer-events="([^"]*)"/.exec(h)![1]);
      const n = expected(view).length;
      expect(mine).toEqual([...Array(n).fill('stroke'), ...Array(n).fill('fill')]);
    }
    for (const h of hits) {
      expect(h).toContain('fill="transparent"');
      expect(h).toContain('stroke="transparent"');
      expect(h).toContain('stroke-width="10"');
      expect(h).toContain('vector-effect="non-scaling-stroke"');
    }
    for (const h of hits) expect(SHAPES.filter((s) => s.d === dOf(h)).map((s) => s.muscle)).toContain(/data-pick="([^"]*)"/.exec(h)![1]);
    // Later wins a tap, so the hit paths come after every shaded path of their figure.
    for (const fig of html.split('<svg ').slice(1, 3)) {
      expect(fig.lastIndexOf('fill="var(--color-hit)"')).toBeLessThan(fig.indexOf('data-pick='));
    }
  });

  it('draws nothing as picked until a muscle is, then every shape of it on both views, out of the way of taps', () => {
    expect(tags(render(), 'var(--color-ink)')).toHaveLength(0);
    for (const muscle of DRAWN) {
      const html = render({ picked: muscle });
      const mine = SHAPES.filter((s) => s.muscle === muscle);
      const ink = tags(html, 'stroke="var(--color-ink)"');
      expect(ink.map(dOf).sort(), muscle).toEqual(mine.flatMap((s) => (s.pair ? [s.d, s.d] : [s.d])).sort());
      expect(tags(html, 'stroke="var(--color-panel)" stroke-width="4"').map(dOf).sort(), muscle).toEqual(ink.map(dOf).sort());
      for (const p of ink) expect(p).toContain('stroke-width="2"');
      // The layer is not a target, and sits above the hit paths.
      expect(html.match(/<g fill="none" pointer-events="none">/g)!.length).toBe(ink.length);
      for (const fig of html.split('<svg ').slice(1, 3).filter((f) => f.includes('var(--color-ink)'))) {
        expect(fig.lastIndexOf('data-pick=')).toBeLessThan(fig.indexOf('stroke="var(--color-ink)"'));
      }
    }
  });

  it('uses theme colors only', () => {
    expect(readFileSync(new URL('./BodyMap.tsx', import.meta.url), 'utf8')).not.toMatch(/#[0-9a-f]{3}|rgba?\(|hsla?\(/i);
  });
});

describe('MuscleCloseUp', () => {
  it('is a picture only: no hit paths', () => {
    const html = renderToStaticMarkup(createElement(MuscleCloseUp, { muscle: 'quads' }));
    expect(html).not.toMatch(/data-pick|pointer-events|stroke="transparent"|var\(--color-ink\)/);
  });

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
