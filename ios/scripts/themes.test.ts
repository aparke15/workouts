import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it } from 'vitest';
import { getAccountSettings, updateAccountSettings } from '../../src/db/account';
import { db } from '../../src/db/db';
import { BUILT_IN_THEMES, THEME_NAMES, checkCustomTheme, customFrom, customTokens, schemeOf, type CustomTheme } from '../../src/domain/theme';

// Desktop replay for the native themes (#123). It needs no Swift build:
// it reads the Swift sources, checks them against src/index.css and the
// web color math, and keeps the web answers embedded in the Swift tests.
// THEME_STAGE=write refreshes that block after a web change.

const root = new URL('../../', import.meta.url);
const source = (path: string) => readFileSync(new URL(path, root), 'utf8');
const TABLE = 'ios/WorkoutKit/Sources/WorkoutDomain/Themes.swift';
const TESTS = 'ios/WorkoutKit/Tests/WorkoutDomainTests/ThemePaletteTests.swift';
const SWIFT_TOKENS: Record<string, string> = {
  base: 'base', panel: 'panel', raised: 'raised', pressed: 'pressed', line: 'line', ink: 'ink', dim: 'dim', faint: 'faint',
  onInk: 'on-ink', inkPressed: 'ink-pressed', hit: 'hit', onHit: 'on-hit', miss: 'miss', bad: 'bad', badLine: 'bad-line',
  badPressed: 'bad-pressed',
};

/** Each theme's tokens in index.css: the defaults (midnight) with its overrides. */
function cssThemes(): Record<string, Record<string, string>> {
  const css = source('src/index.css');
  const vars = (block: string) => Object.fromEntries([...block.matchAll(/--color-([\w-]+):\s*([^;]+);/g)].map((m) => [m[1]!, m[2]!.trim()]));
  const defaults = vars(/@theme \{([^}]*)\}/.exec(css)![1]!);
  const out: Record<string, Record<string, string>> = { midnight: defaults };
  for (const m of css.matchAll(/:root\[data-theme='([\w-]+)'\] \{([^}]*)\}/g)) out[m[1]!] = { ...defaults, ...vars(m[2]!) };
  return out;
}

/** rgb(r g b / a) as Swift writes it: 0xrrggbb and the opacity. */
function scrim(value: string): [string, number] {
  const m = /^rgb\((\d+) (\d+) (\d+) \/ ([\d.]+)\)$/.exec(value)!;
  return ['#' + [m[1], m[2], m[3]].map((n) => Number(n).toString(16).padStart(2, '0')).join(''), Number(m[4])];
}

it('native built-in table matches BUILT_IN_THEMES and index.css', () => {
  const swift = source(TABLE);
  const entries = [...swift.matchAll(/\.init\(id: "([\w-]+)", label: "([\w ]+)", scheme: \.(\w+), tokens: ThemeTokens\(([^)]*)\)\)/g)];
  expect(entries.map((m) => [m[1], m[2], m[3]])).toEqual(BUILT_IN_THEMES.map((t) => [t.id, t.label, t.scheme]));
  const css = cssThemes();
  expect(Object.keys(css).sort()).toEqual(BUILT_IN_THEMES.map((t) => t.id).sort());
  for (const m of entries) {
    const fields = Object.fromEntries([...m[4]!.matchAll(/(\w+): (0x[0-9a-f]{6}|[\d.]+)/g)].map((f) => [f[1]!, f[2]!]));
    const want = css[m[1]!]!;
    for (const [name, token] of Object.entries(SWIFT_TOKENS)) expect('#' + fields[name]!.slice(2), `${m[1]} ${name}`).toBe(want[token]);
    const [color, opacity] = scrim(want['scrim']!);
    expect(['#' + fields['scrim']!.slice(2), Number(fields['scrimOpacity'])], `${m[1]} scrim`).toEqual([color, opacity]);
  }
});

it('the existing Midnight and Paper statics stay the index.css values', () => {
  const swift = source('ios/WorkoutGuy/WorkoutTheme.swift');
  const css = cssThemes();
  for (const id of ['midnight', 'paper']) {
    const block = new RegExp(`static let ${id} = WorkoutTheme\\(([^]*?)scrim:`).exec(swift)![1]!;
    const values = Object.fromEntries([...block.matchAll(/(\w+): rgb\(0x([0-9a-f]{6})\)/g)].map((f) => [f[1]!, '#' + f[2]!]));
    expect(Object.keys(values).sort()).toEqual(Object.keys(SWIFT_TOKENS).sort());
    for (const [name, token] of Object.entries(SWIFT_TOKENS)) expect(values[name], `${id} ${name}`).toBe(css[id]![token]);
  }
});

it('native validation accepts exactly the web theme names', () => {
  const swift = source('ios/WorkoutKit/Sources/WorkoutDomain/Validation.swift');
  const list = /let themes =\s*"([^"]+)"/.exec(swift)![1]!.split(' ');
  expect(list).toEqual([...THEME_NAMES]);
});

const CUSTOM: CustomTheme[] = [
  ...BUILT_IN_THEMES.map((t) => customFrom(t.id)),
  { base: '#777777', ink: '#888888', accent: '#7a7a7a' },
  { base: '#ffffff', ink: '#18181b', accent: '#ffff00' },
  { base: '#808080', ink: '#000000', accent: '#ffffff' },
  { base: '#0B1220', ink: '#E8EEFC', accent: '#5EEAD4' },
  { base: '#336699', ink: '#ffffff', accent: '#ffcc00' },
  { base: '#f0f0f0', ink: '#606060', accent: '#00aa00' },
];

/** The web's answers, keyed like the Swift test reads them. */
async function webCases() {
  const custom = CUSTOM.map((t) => {
    const check = checkCustomTheme(t);
    return { theme: t, scheme: schemeOf(t.base), ok: check.ok, text: check.text, accent: check.accent,
      fixed: [check.text.toFixed(1), check.accent.toFixed(1)], problems: check.problems.length,
      tokens: customTokens(t) };
  });
  // Rows as another phone or a backup could leave them, read by getAccountSettings.
  const colors = { base: '#102030', ink: '#f0f0f0', accent: '#ffaa00' };
  const rows: Record<string, unknown>[] = [
    {}, { theme: 'custom' }, { theme: 'custom', customTheme: colors }, { theme: 'navy', customTheme: colors },
    { theme: 'system' }, { theme: 'paper', deletedAt: 5 }, { theme: 'contrast', unit: 'kg' },
  ];
  const settings = [{ row: null, theme: (await getAccountSettings()).theme, custom: null }];
  for (const row of rows) {
    await db.accountSettings.put({ id: 'settings', createdAt: 1, updatedAt: 2, ...row } as never);
    const s = await getAccountSettings();
    settings.push({ row: row as never, theme: s.theme, custom: (s.customTheme ?? null) as never });
  }
  // updateAccountSettings keeps the other settings and the custom colors.
  await db.accountSettings.put({ id: 'settings', createdAt: 1, updatedAt: 2, unit: 'kg', countdown: 3, workoutView: 'combined', customTheme: colors } as never);
  await updateAccountSettings({ theme: 'plum' });
  const { createdAt, updatedAt, ...kept } = (await db.accountSettings.get('settings'))!;
  expect([createdAt, updatedAt > 2]).toEqual([1, true]);
  return { custom, settings, update: kept };
}

it('keeps the web answers embedded in the Swift domain test', async () => {
  await db.delete();
  await db.open();
  const cases = await webCases();
  const block = ['[', ...cases.custom.map((c, i) => JSON.stringify(c) + (i < cases.custom.length - 1 ? ',' : '')), ']'].join('\n');
  const json = `{\n"custom": ${block},\n"settings": ${JSON.stringify(cases.settings)},\n"update": ${JSON.stringify(cases.update)}\n}`;
  const tests = source(TESTS);
  const marker = /(\/\/ BEGIN web theme cases\nprivate let webCases = ##"""\n)([^]*?)(\n"""##\n\/\/ END web theme cases)/;
  expect(marker.test(tests)).toBe(true);
  if (process.env.THEME_STAGE === 'write') {
    writeFileSync(new URL(TESTS, root), tests.replace(marker, (_, a, __, c) => a + json + c));
    return;
  }
  expect(JSON.parse(marker.exec(tests)![2]!)).toEqual(JSON.parse(json));
});
