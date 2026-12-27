import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it } from 'vitest';
import { BUILT_IN_THEMES, checkCustomTheme, contrast, customTokens, mix, schemeOf, textOn, type CustomTheme } from '../../src/domain/theme';

// Desktop replay for how the phone paints a theme (#123), with no Swift
// build. It repeats the math in ThemePresentation.swift on the web's own
// tokens, proves every built-in theme passes unchanged, and keeps the
// answers for boundary custom palettes embedded in the Swift test.
// THEME_STAGE=write refreshes that block.

const root = new URL('../../', import.meta.url);
const source = (path: string) => readFileSync(new URL(path, root), 'utf8');
const SWIFT = 'ios/WorkoutKit/Sources/WorkoutDomain/ThemePresentation.swift';
const TESTS = 'ios/WorkoutKit/Tests/WorkoutDomainTests/ThemePresentationTests.swift';

type Tokens = Record<string, string>;
const MIN_TEXT = 4.5;
const MIN_MARK = 3;
const MIN_KNOB = 1.3;
const SYSTEM_SURFACE = { dark: '#2c2c2e', light: '#f2f2f7' };
const NEUTRAL_FILL = { dark: '#8e8e93', light: '#636366' };

const passes = (color: string, surfaces: [string, number][]) => surfaces.every(([s, min]) => contrast(color, s) >= min);
function stepped(color: string, pole: string, readable: (c: string) => boolean): string | null {
  for (let step = 0; step <= 10; step++) {
    const next = mix(color, pole, step / 10);
    if (readable(next)) return next;
  }
  return null;
}

/** ThemePresentation.init, line for line. */
function present(src: Tokens, scheme: 'dark' | 'light') {
  const t = { ...src };
  const card = (step: number, scale: number) => mix(src.base!, src.ink!, (step * scale) / 10);
  const unreadable = (panel: string, raised: string) => contrast(src.ink!, panel) < MIN_TEXT || contrast(src.ink!, raised) < MIN_TEXT;
  if (unreadable(src.panel!, src.raised!)) {
    let scale = 10;
    do scale -= 1;
    while (scale > 0 && unreadable(card(0.06, scale), card(0.11, scale)));
    t.panel = card(0.06, scale);
    t.raised = card(0.11, scale);
    t.pressed = card(0.22, scale);
  }
  const text: [string, number][] = [[t.base!, MIN_TEXT], [t.panel!, MIN_TEXT], [t.raised!, MIN_TEXT]];
  if (!passes(t.dim!, text)) t.dim = stepped(t.dim!, t.ink!, (c) => passes(c, text)) ?? t.ink!;
  const pressedInk = (scale: number) => mix(src.ink!, src.base!, (0.2 * scale) / 10);
  if (contrast(t['on-ink']!, t['ink-pressed']!) < MIN_MARK) {
    let scale = 10;
    do scale -= 1;
    while (scale > 0 && contrast(t['on-ink']!, pressedInk(scale)) < MIN_MARK);
    t['ink-pressed'] = pressedInk(scale);
  }
  const marks: [string, number][] = [[t.base!, MIN_MARK], [t.panel!, MIN_MARK], [t.raised!, MIN_MARK]];
  if (!passes(t.hit!, marks)) {
    t.hit = stepped(t.hit!, t.ink!, (c) => passes(c, marks)) ?? t.ink!;
    t['on-hit'] = textOn(t.hit);
  }
  if (!passes(t.miss!, marks)) t.miss = stepped(t.miss!, t.ink!, (c) => passes(c, marks)) ?? t.ink!;
  if (!passes(t.bad!, text)) t.bad = stepped(t.bad!, t.ink!, (c) => passes(c, text)) ?? t.ink!;
  if (contrast(t.bad!, t['bad-pressed']!) < MIN_MARK) t['bad-pressed'] = t.pressed!;
  const page: [string, number][] = [[t.base!, MIN_TEXT], [t.panel!, MIN_TEXT]];
  const surface = SYSTEM_SURFACE[scheme];
  const systemTint = contrast(t.ink!, surface) >= MIN_TEXT ? t.ink! : textOn(surface);
  const fill: [string, number][] = [['#ffffff', MIN_MARK], [surface, MIN_MARK]];
  return {
    tokens: t,
    adjusted: Object.keys(src).some((k) => src[k] !== t[k]),
    hitText: stepped(t.hit!, t.ink!, (c) => passes(c, page)) ?? t.ink!,
    missText: stepped(t.miss!, t.ink!, (c) => passes(c, page)) ?? t.ink!,
    switchOn: stepped(t.hit!, '#000000', (c) => contrast(c, '#ffffff') >= MIN_KNOB) ?? t.hit!,
    filled: stepped(t.hit!, '#000000', (c) => passes(c, fill)) ?? stepped(t.hit!, '#ffffff', (c) => passes(c, fill)) ?? NEUTRAL_FILL[scheme],
    systemTint,
    systemPrompt: stepped(t.dim!, systemTint, (c) => contrast(c, surface) >= MIN_TEXT) ?? systemTint,
  };
}

/** Each theme's tokens in index.css: the defaults (midnight) with its overrides. */
function cssThemes(): Record<string, Tokens> {
  const css = source('src/index.css');
  const vars = (block: string) => Object.fromEntries([...block.matchAll(/--color-([\w-]+):\s*([^;]+);/g)].map((m) => [m[1]!, m[2]!.trim()]));
  const defaults = vars(/@theme \{([^}]*)\}/.exec(css)![1]!);
  const out: Record<string, Tokens> = { midnight: defaults };
  for (const m of css.matchAll(/:root\[data-theme='([\w-]+)'\] \{([^}]*)\}/g)) out[m[1]!] = { ...defaults, ...vars(m[2]!) };
  return out;
}

/** Accepted by the web editor, and hard on the derived tokens. */
const CUSTOM: [string, CustomTheme][] = [
  ['white floor', { base: '#ffffff', ink: '#767676', accent: '#949494' }],
  ['black floor', { base: '#000000', ink: '#757575', accent: '#5a5a5a' }],
  ['medium gray', { base: '#777777', ink: '#000000', accent: '#ffffff' }],
  ['green gray', { base: '#738373', ink: '#080810', accent: '#ffffff' }],
  ['slate', { base: '#455365', ink: '#f4f7fc', accent: '#fdd343' }],
  ['pale dark', { base: '#a8a8a8', ink: '#000000', accent: '#000080' }],
  ['accent is secondary text', { base: '#000000', ink: '#ffffff', accent: '#b3b3b3' }],
  ['accent is the error red', { base: '#121323', ink: '#e7e1d7', accent: '#f87171' }],
  ['orange on navy', { base: '#0b1220', ink: '#e8eefc', accent: '#ffaa00' }],
  ['warm', { base: '#f4ede3', ink: '#413734', accent: '#9a543a' }],
  // Chromatic mixes are not monotonic: this secondary text passes on raised cards and fails on the page.
  ['two hues', { base: '#c00d4f', ink: '#0cfece', accent: '#ffffff' }],
  // The pressed primary fill drops its label below 3:1.
  ['pressed fill', { base: '#5401cb', ink: '#15d11a', accent: '#ffffff' }],
];

it('the Swift constants are the ones replayed here', () => {
  const swift = source(SWIFT);
  expect(/static let minText = ([\d.]+)/.exec(swift)![1]).toBe(String(MIN_TEXT));
  expect(/static let minMark = ([\d.]+)/.exec(swift)![1]).toBe(MIN_MARK.toFixed(1));
  expect(/static let minKnob = ([\d.]+)/.exec(swift)![1]).toBe(String(MIN_KNOB));
  expect(/\.dark: 0x([0-9a-f]{6}), \.light: 0x([0-9a-f]{6})/.exec(swift)!.slice(1, 3).map((v) => '#' + v))
    .toEqual([SYSTEM_SURFACE.dark, SYSTEM_SURFACE.light]);
  expect(/neutralFill[^=]*= \[\.dark: 0x([0-9a-f]{6}), \.light: 0x([0-9a-f]{6})/.exec(swift)!.slice(1, 3).map((v) => '#' + v))
    .toEqual([NEUTRAL_FILL.dark, NEUTRAL_FILL.light]);
  for (const step of ['0.06', '0.11', '0.22']) expect(swift, step).toContain(`card(${step}, scale)`);
  expect(swift).toContain('step * Double(scale) / 10');
  expect(swift).toContain('0.2 * Double(scale) / 10');
});

it('every built-in theme is painted with its index.css tokens', () => {
  const css = cssThemes();
  expect(Object.keys(css)).toHaveLength(26);
  const moved: Record<string, string[]> = { hitText: [], missText: [] };
  for (const theme of BUILT_IN_THEMES) {
    const { scrim: _, ...tokens } = css[theme.id]!;
    const shown = present(tokens, theme.scheme);
    expect(shown.tokens, theme.id).toEqual(tokens);
    expect([shown.adjusted, shown.switchOn, shown.systemTint], theme.id).toEqual([false, tokens.hit, tokens.ink]);
    expect(contrast(shown.systemPrompt, SYSTEM_SURFACE[theme.scheme]), theme.id).toBeGreaterThanOrEqual(MIN_TEXT);
    if (contrast(tokens.dim!, SYSTEM_SURFACE[theme.scheme]) >= MIN_TEXT) expect(shown.systemPrompt, theme.id).toBe(tokens.dim);
    expect(Math.min(contrast(shown.filled, '#ffffff'), contrast(shown.filled, SYSTEM_SURFACE[theme.scheme])), theme.id).toBeGreaterThanOrEqual(MIN_MARK);
    if (shown.hitText !== tokens.hit) moved.hitText!.push(theme.id);
    if (shown.missText !== tokens.miss) moved.missText!.push(theme.id);
  }
  // Normal-sized accent or warning text on a card is short of 4.5:1 in these
  // light themes. Only that text is strengthened. Fills and marks keep the token.
  expect(moved).toEqual({
    hitText: ['sand', 'cream', 'parchment', 'wheat'],
    missText: ['sand', 'mist', 'blush', 'lilac', 'wheat'],
  });
});

it('a custom copy of a built-in theme loses its hand-tuned status colors', () => {
  // "Start from a theme" copies three colors. The error and warning colors
  // then come from the two fixed sets, which these warm themes had replaced.
  const adjusted = BUILT_IN_THEMES.filter((theme) => {
    const { scrim: _, ...derived } = customTokens({ base: theme.base, ink: theme.ink, accent: theme.accent });
    const shown = present(derived, theme.scheme);
    const moved = Object.keys(derived).filter((k) => derived[k] !== shown.tokens[k]);
    expect(moved, theme.id).toEqual(shown.adjusted ? ['bad'] : []);
    return shown.adjusted;
  });
  expect(adjusted.map((t) => t.id)).toEqual(['espresso', 'walnut', 'cocoa', 'wheat']);
});

function shown(theme: CustomTheme) {
  const { scrim: _, ...tokens } = customTokens(theme);
  const scheme = schemeOf(theme.base);
  return { theme, scheme, web: tokens, ...present(tokens, scheme) };
}

function cases() {
  return CUSTOM.map(([name, theme]) => {
    expect(checkCustomTheme(theme).ok, name).toBe(true);
    return { name, ...shown(theme) };
  });
}

/** Every pair the phone paints, for one custom theme: the ones that fall short. */
function unreadable(c: ReturnType<typeof shown>): string[] {
  const t = c.tokens;
  const least = (color: string, surfaces: string[]) => Math.min(...surfaces.map((s) => contrast(color, s)));
  const cards = [t.base!, t.panel!, t.raised!];
  const short: string[] = [];
  // The three chosen colors and the borders are never moved.
  if (t.base !== c.theme.base || t.ink !== c.theme.ink || t.line !== c.web.line || t['on-ink'] !== c.web['on-ink']) short.push('moved');
  const text = { ink: least(t.ink!, cards), dim: least(t.dim!, cards), bad: least(t.bad!, cards),
    hitText: least(c.hitText, cards.slice(0, 2)), missText: least(c.missText, cards.slice(0, 2)),
    onHit: contrast(t['on-hit']!, t.hit!), onInk: contrast(t['on-ink']!, t.ink!), alerts: contrast(c.systemTint, SYSTEM_SURFACE[c.scheme]),
    prompt: contrast(c.systemPrompt, SYSTEM_SURFACE[c.scheme]) };
  for (const [pair, ratio] of Object.entries(text)) if (ratio < MIN_TEXT) short.push(`${pair} ${ratio.toFixed(2)}`);
  const marks = { hit: least(t.hit!, cards), miss: least(t.miss!, cards), pressedInk: contrast(t['on-ink']!, t['ink-pressed']!),
    pressedDelete: contrast(t.bad!, t['bad-pressed']!), filled: contrast(c.filled, '#ffffff'),
    calendar: contrast(c.filled, SYSTEM_SURFACE[c.scheme]) };
  for (const [pair, ratio] of Object.entries(marks)) if (ratio < MIN_MARK) short.push(`${pair} ${ratio.toFixed(2)}`);
  if (contrast(c.switchOn, '#ffffff') < MIN_KNOB) short.push('knob');
  return short;
}
const readable = (c: ReturnType<typeof shown>, name: string) => expect(unreadable(c), name).toEqual([]);

it('boundary custom palettes end up readable on every surface', () => {
  for (const c of cases()) readable(c, c.name);
});

it('twenty thousand accepted palettes end up readable on every surface', () => {
  // A fixed sequence, so a failure names a palette that can be replayed.
  let seed = 0x2f6e2b1;
  const next = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0);
  const color = () => '#' + (next() >>> 8).toString(16).padStart(6, '0');
  let accepted = 0;
  let adjusted = 0;
  while (accepted < 20000) {
    const theme = { base: color(), ink: color(), accent: color() };
    if (!checkCustomTheme(theme).ok) continue;
    accepted += 1;
    const c = shown(theme);
    if (c.adjusted) adjusted += 1;
    if (unreadable(c).length) readable(c, JSON.stringify(theme));
  }
  // Most random palettes sit on a mid-tone page, where the fixed status colors need help.
  expect(adjusted).toBeGreaterThan(0);
}, 60_000);

it('names what three colors cannot settle', () => {
  const by = Object.fromEntries(cases().map((c) => [c.name, c]));
  // Text at the 4.5:1 floor leaves no room for a card step: cards go flat and keep their border.
  expect([by['white floor']!.tokens.raised, by['white floor']!.tokens.line]).toEqual(['#ffffff', '#e4e4e4']);
  // The fixed error red fails on this mid-tone page. The page uses its text color.
  expect(by['medium gray']!.tokens.bad).toBe('#000000');
  expect(by['medium gray']!.scheme).toBe('dark');
  const gray = by['medium gray']!;
  expect(contrast(gray.tokens.dim!, SYSTEM_SURFACE.dark)).toBeLessThan(MIN_TEXT);
  expect(contrast(gray.systemPrompt, SYSTEM_SURFACE.dark)).toBeGreaterThanOrEqual(MIN_TEXT);
  expect(gray.systemPrompt).not.toBe(gray.systemTint);
  // The accent can equal secondary text or the error color. Marks need a shape or a word.
  expect(by['accent is secondary text']!.tokens.hit).toBe(by['accent is secondary text']!.tokens.dim);
  expect(by['accent is the error red']!.tokens.hit).toBe(by['accent is the error red']!.tokens.bad);
  // An ordinary custom theme is painted exactly as the web derives it.
  expect([by['orange on navy']!.adjusted, by['warm']!.adjusted]).toEqual([false, false]);
  // Secondary text that passes on a raised card can still fail on the page.
  const hues = by['two hues']!;
  expect(contrast(hues.web.dim!, hues.web.raised!)).toBeGreaterThanOrEqual(MIN_TEXT);
  expect(contrast(hues.web.dim!, hues.web.base!)).toBeLessThan(MIN_TEXT);
  expect(hues.tokens.dim).not.toBe(hues.web.dim);
  // The pressed primary fill is shortened, never lengthened.
  const pressed = by['pressed fill']!;
  expect(contrast(pressed.web['on-ink']!, pressed.web['ink-pressed']!)).toBeLessThan(MIN_MARK);
  expect(contrast(pressed.tokens.ink!, pressed.tokens['ink-pressed']!)).toBeLessThan(contrast(pressed.web.ink!, pressed.web['ink-pressed']!));
});

it('keeps the answers embedded in the Swift domain test', () => {
  const rows = cases().map(({ web: _, ...c }) => JSON.stringify(c));
  const json = `{\n"cases": [\n${rows.join(',\n')}\n]\n}`;
  const tests = source(TESTS);
  const marker = /(\/\/ BEGIN theme presentation cases\nprivate let presentationCases = ##"""\n)([^]*?)(\n"""##\n\/\/ END theme presentation cases)/;
  expect(marker.test(tests)).toBe(true);
  if (process.env.THEME_STAGE === 'write') {
    writeFileSync(new URL(TESTS, root), tests.replace(marker, (_, a, __, c) => a + json + c));
    return;
  }
  expect(JSON.parse(marker.exec(tests)![2]!)).toEqual(JSON.parse(json));
});
