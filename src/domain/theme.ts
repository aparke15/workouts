/*
 * Themes: a name for one of the built-in sets of color tokens (src/index.css), "system" (follows
 * the phone's light or dark mode), or "custom": three colors the person picks, from which every
 * other token is worked out here. Pure functions; applying a theme to the page is in ui/theme.ts.
 */

export const BUILT_IN_THEMES = [
  { id: 'midnight', label: 'midnight', scheme: 'dark', base: '#000000', panel: '#171717', ink: '#fafafa', accent: '#a3e635' },
  { id: 'graphite', label: 'graphite', scheme: 'dark', base: '#18181b', panel: '#232327', ink: '#f4f4f5', accent: '#a3e635' },
  { id: 'navy', label: 'navy', scheme: 'dark', base: '#0b1220', panel: '#111b2e', ink: '#e8eefc', accent: '#5eead4' },
  { id: 'paper', label: 'paper', scheme: 'light', base: '#ffffff', panel: '#f4f4f5', ink: '#18181b', accent: '#15803d' },
  { id: 'sand', label: 'sand', scheme: 'light', base: '#fbf7f0', panel: '#f3ecdf', ink: '#292017', accent: '#3f7d20' },
  { id: 'mist', label: 'mist', scheme: 'light', base: '#f5f8fc', panel: '#e9eff7', ink: '#0f1a2b', accent: '#0f766e' },
] as const;

export type BuiltInTheme = (typeof BUILT_IN_THEMES)[number]['id'];
export type ThemeName = BuiltInTheme | 'system' | 'custom';
export const THEME_NAMES: readonly ThemeName[] = ['system', ...BUILT_IN_THEMES.map((t) => t.id), 'custom'];

export interface CustomTheme {
  /** Page background, text, accent: #rrggbb. */
  base: string;
  ink: string;
  accent: string;
}

export const isHex = (v: unknown): v is string => typeof v === 'string' && /^#[0-9a-f]{6}$/i.test(v);

// ---------- color math ----------

type RGB = [number, number, number];
const rgb = (hex: string): RGB => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16)) as RGB;
const hex = ([r, g, b]: RGB): string =>
  `#${[r, g, b]
    .map((c) =>
      Math.round(Math.min(255, Math.max(0, c)))
        .toString(16)
        .padStart(2, '0'),
    )
    .join('')}`;

/** `a` moved `t` (0..1) of the way toward `b`. */
export function mix(a: string, b: string, t: number): string {
  const [x, y] = [rgb(a), rgb(b)];
  return hex([0, 1, 2].map((i) => x[i]! + (y[i]! - x[i]!) * t) as RGB);
}

/** WCAG relative luminance. */
export function luminance(c: string): number {
  const [r, g, b] = rgb(c).map((v) => {
    const s = v / 255;
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  }) as RGB;
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/** WCAG contrast ratio, 1 to 21. */
export function contrast(a: string, b: string): number {
  const [l1, l2] = [luminance(a), luminance(b)].sort((x, y) => y - x) as [number, number];
  return (l1 + 0.05) / (l2 + 0.05);
}

/** Black or white, whichever reads better on `c`. */
export const textOn = (c: string): string => (contrast(c, '#000000') >= contrast(c, '#ffffff') ? '#000000' : '#ffffff');

// ---------- custom themes ----------

/** Body text needs 4.5:1 against the page (WCAG AA); the accent, used for marks and charts, 3:1. */
export const MIN_TEXT_CONTRAST = 4.5;
export const MIN_ACCENT_CONTRAST = 3;

export interface ThemeCheck {
  ok: boolean;
  text: number;
  accent: number;
  problems: string[];
}

export function checkCustomTheme(t: CustomTheme): ThemeCheck {
  const text = contrast(t.ink, t.base);
  const accent = contrast(t.accent, t.base);
  const problems: string[] = [];
  if (text < MIN_TEXT_CONTRAST) problems.push(`text is hard to read on that background (${text.toFixed(1)}:1, needs ${MIN_TEXT_CONTRAST}:1).`);
  if (accent < MIN_ACCENT_CONTRAST) problems.push(`the accent doesn't stand out from the background (${accent.toFixed(1)}:1, needs ${MIN_ACCENT_CONTRAST}:1).`);
  return { ok: problems.length === 0, text, accent, problems };
}

/** Light or dark, from the background. */
export const schemeOf = (base: string): 'light' | 'dark' => (luminance(base) > 0.4 ? 'light' : 'dark');

/** Every color token for a custom theme, worked out from its three colors. */
export function customTokens(t: CustomTheme): Record<string, string> {
  const light = schemeOf(t.base) === 'light';
  const toward = (n: number) => mix(t.base, t.ink, n);
  return {
    base: t.base,
    panel: toward(0.06),
    raised: toward(0.11),
    pressed: toward(0.22),
    line: toward(0.2),
    ink: t.ink,
    dim: toward(0.7),
    faint: toward(0.5),
    'on-ink': t.base,
    'ink-pressed': mix(t.ink, t.base, 0.2),
    hit: t.accent,
    'on-hit': textOn(t.accent),
    miss: light ? '#b45309' : '#fbbf24',
    bad: light ? '#b91c1c' : '#f87171',
    'bad-line': light ? '#fca5a5' : '#7f1d1d',
    'bad-pressed': light ? '#fee2e2' : '#450a0a',
    scrim: light ? 'rgb(0 0 0 / 0.4)' : 'rgb(0 0 0 / 0.7)',
  };
}

/** A starting point for the custom theme editor: a built-in theme's colors. */
export function customFrom(id: BuiltInTheme): CustomTheme {
  const t = BUILT_IN_THEMES.find((x) => x.id === id)!;
  return { base: t.base, ink: t.ink, accent: t.accent };
}
