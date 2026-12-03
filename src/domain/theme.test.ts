import { readFileSync } from 'node:fs';
import { MARK_COLORS } from './types';
import { describe, expect, it } from 'vitest';
import { BUILT_IN_THEMES, checkCustomTheme, contrast, customFrom, customTokens, mix, schemeOf, textOn } from './theme';

/** The token values of each theme in index.css: the defaults (midnight) with each theme's overrides. */
function cssThemes(): Record<string, Record<string, string>> {
  const css = readFileSync(new URL('../index.css', import.meta.url), 'utf8');
  const vars = (block: string) => Object.fromEntries([...block.matchAll(/--color-([\w-]+):\s*([^;]+);/g)].map((m) => [m[1]!, m[2]!.trim()]));
  const defaults = vars(/@theme \{([^}]*)\}/.exec(css)![1]!);
  const out: Record<string, Record<string, string>> = { midnight: defaults };
  for (const m of css.matchAll(/:root\[data-theme='([\w-]+)'\] \{([^}]*)\}/g)) out[m[1]!] = { ...defaults, ...vars(m[2]!) };
  return out;
}

describe('color math', () => {
  it('measures contrast the WCAG way and picks readable text', () => {
    expect(contrast('#000000', '#ffffff')).toBeCloseTo(21, 0);
    expect(contrast('#777777', '#777777')).toBe(1);
    expect(mix('#000000', '#ffffff', 0.5)).toBe('#808080');
    expect(textOn('#a3e635')).toBe('#000000');
    expect(textOn('#15803d')).toBe('#ffffff');
    expect(schemeOf('#fbf7f0')).toBe('light');
    expect(schemeOf('#0b1220')).toBe('dark');
  });
});

describe('built-in themes', () => {
  const themes = cssThemes();

  it('has a CSS block for every theme in the list, and the list matches its CSS', () => {
    expect(Object.keys(themes).sort()).toEqual(BUILT_IN_THEMES.map((t) => t.id).sort());
    for (const t of BUILT_IN_THEMES) {
      const v = themes[t.id]!;
      expect([v['base'], v['panel'], v['ink'], v['hit']], t.id).toEqual([t.base, t.panel, t.ink, t.accent]);
    }
  });

  it.each(BUILT_IN_THEMES.map((t) => t.id))('%s is readable', (id) => {
    const v = themes[id]!;
    for (const bg of ['base', 'panel', 'raised']) {
      expect(contrast(v['ink']!, v[bg]!), `ink on ${bg}`).toBeGreaterThanOrEqual(4.5);
      expect(contrast(v['dim']!, v[bg]!), `dim on ${bg}`).toBeGreaterThanOrEqual(4.5);
      expect(contrast(v['hit']!, v[bg]!), `accent on ${bg}`).toBeGreaterThanOrEqual(3);
      expect(contrast(v['miss']!, v[bg]!), `miss on ${bg}`).toBeGreaterThanOrEqual(3);
      expect(contrast(v['bad']!, v[bg]!), `danger on ${bg}`).toBeGreaterThanOrEqual(4.5);
    }
    expect(contrast(v['on-ink']!, v['ink']!), 'text on ink').toBeGreaterThanOrEqual(4.5);
    expect(contrast(v['on-hit']!, v['hit']!), 'text on the accent').toBeGreaterThanOrEqual(4.5);
    expect(contrast(v['faint']!, v['base']!), 'inactive tabs').toBeGreaterThanOrEqual(3);
  });
});

describe('calendar dots', () => {
  const css = readFileSync(new URL('../index.css', import.meta.url), 'utf8');
  const dots = (block: string) => Object.fromEntries([...block.matchAll(/--dot-([\w-]+):\s*([^;]+);/g)].map((m) => [m[1]!, m[2]!.trim()]));
  const dark = dots(/^:root \{([^}]*)\}/m.exec(css)![1]!);
  const light = dots(/:root\[data-scheme='light'\] \{([^}]*)\}/.exec(css)![1]!);
  const themes = cssThemes();

  it('has every color for dark and light themes', () => {
    const named = MARK_COLORS.filter((c) => c !== 'accent' && c !== 'white');
    expect(Object.keys(dark).sort()).toEqual([...named].sort());
    expect(Object.keys(light).sort()).toEqual([...named].sort());
  });

  it.each(BUILT_IN_THEMES.map((t) => [t.id, t.scheme] as const))('every dot shows up in %s', (id, scheme) => {
    const v = themes[id]!;
    for (const [color, value] of Object.entries(scheme === 'dark' ? dark : light)) {
      for (const bg of ['base', 'panel', 'raised']) expect(contrast(value, v[bg]!), `${color} on ${bg}`).toBeGreaterThanOrEqual(3);
    }
  });
});

describe('custom themes', () => {
  it('refuses unreadable combinations and says why', () => {
    expect(checkCustomTheme({ base: '#000000', ink: '#ffffff', accent: '#a3e635' }).ok).toBe(true);
    const grey = checkCustomTheme({ base: '#777777', ink: '#888888', accent: '#7a7a7a' });
    expect(grey.ok).toBe(false);
    expect(grey.problems).toHaveLength(2);
    expect(grey.problems[0]).toMatch(/text is hard to read/);
  });

  it('works out every token, readable when the three colors are', () => {
    for (const t of BUILT_IN_THEMES) {
      const tokens = customTokens(customFrom(t.id));
      expect(Object.keys(tokens).sort()).toEqual(Object.keys(cssThemes()['midnight']!).sort());
      expect(contrast(tokens['dim']!, tokens['panel']!), `${t.id} dim`).toBeGreaterThanOrEqual(4.5);
      expect(contrast(tokens['on-hit']!, tokens['hit']!), `${t.id} on accent`).toBeGreaterThanOrEqual(4.5);
    }
  });
});
