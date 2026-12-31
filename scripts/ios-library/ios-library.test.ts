import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { beforeAll, expect, it, vi } from 'vitest';
import { BUILT_IN, findInLibrary, libraryKey, searchLibrary, similarTo } from '../../src/domain/library';
import howtos from '../../src/data/howtos/howtos.json';
import rig from '../../src/data/howtos/rig.json';
import { CASES_PATH, GUIDES_PATH, LIBRARY_PATH, bundledEntries, cases, casesText, guidesText, libraryText, type BundledEntry } from './generate';
import { SHARED_PATH, sharedCases, sharedText } from './shared';

/*
 * The iPhone's bundled exercise library and its search cases (see generate.ts). With
 * IOS_LIBRARY_WRITE=1 (pnpm ios:library) this writes both files; otherwise (pnpm test) it fails
 * when a committed file differs from what the catalog now generates.
 *
 * The last test follows the rules in ios/WorkoutKit/Sources/WorkoutDomain/ExerciseLibrary.swift
 * using only the bundled file, and compares them with the web's search for every name in the
 * catalog. It shows the file carries all the phone needs (hand-written flags, alphabetical ranks).
 * The Swift tests check the Swift code itself against the committed cases.
 */

const WRITE = process.env['IOS_LIBRARY_WRITE'] === '1';

// The phone ships English alphabetical ranks. Run the web reference in
// that same locale regardless of the machine generating or checking it.
beforeAll(() => {
  const compare = String.prototype.localeCompare;
  const english = new Intl.Collator('en');
  const spy = vi.spyOn(String.prototype, 'localeCompare').mockImplementation(
    function (this: string, other, locales, options) {
      return locales === undefined && options === undefined
        ? english.compare(this, other)
        : compare.call(this, other, locales, options);
    });
  return () => spy.mockRestore();
});

it.runIf(WRITE)('writes the bundled library, guides and search cases', () => {
  for (const [path, text] of [[LIBRARY_PATH, libraryText()], [GUIDES_PATH, guidesText()], [CASES_PATH, casesText()], [SHARED_PATH, sharedText()]] as const) {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, text);
  }
});

it('reassembles the web instructions from the two phone resources and covers every demo', () => {
  const { guides } = JSON.parse(readFileSync(GUIDES_PATH, 'utf8'));
  const { entries }: { entries: BundledEntry[] } = JSON.parse(readFileSync(LIBRARY_PATH, 'utf8'));
  const assembled = Object.fromEntries(entries.map(({ name, cues }) => {
    const key = libraryKey(name);
    return [key, { ...guides[key], cues }];
  }));
  expect(assembled).toEqual(howtos.howtos);
  for (const key of Object.keys(rig.demos)) expect(Object.hasOwn(assembled, key), key).toBe(true);
});

it.runIf(!WRITE)('the committed library and search cases match the catalog (pnpm ios:library to refresh)', () => {
  expect(readFileSync(LIBRARY_PATH, 'utf8')).toBe(libraryText());
  expect(readFileSync(GUIDES_PATH, 'utf8')).toBe(guidesText());
  expect(readFileSync(CASES_PATH, 'utf8')).toBe(casesText());
  expect(casesText()).toBe(casesText());
  expect(readFileSync(SHARED_PATH, 'utf8')).toBe(sharedText());
});

it('every bundled exercise has cues, and the cases cover matches, misses and each metric', () => {
  const entries = bundledEntries();
  expect(entries.filter((e) => e.cues.length === 0).map((e) => e.name)).toEqual([]);
  const c = cases();
  expect(c.entries).toBe(entries.length);
  expect(c.search.length).toBeGreaterThan(400);
  expect(c.search.some((s) => s.names.length === 0 && s.query.trim() !== '')).toBe(true);
  expect(c.search.some((s) => s.names.length === s.limit)).toBe(true);
  for (const m of ['weight_reps', 'reps_only', 'time']) expect(c.search.some((s) => s.metric === m && s.names.length > 0)).toBe(true);
  expect(c.swaps.some((s) => s.names.length === 5)).toBe(true);
  expect(c.swaps.some((s) => s.names.length === 0)).toBe(true);
  expect(c.find.some(([typed, name]) => name !== null && name !== typed.trim().toLowerCase())).toBe(true);
});

it('the shared library cases cover good and bad rows, clashes and names done before', () => {
  const c = sharedCases();
  const entries = c.parse.map((p) => p.entry);
  expect(entries.filter((e) => e === null).length).toBeGreaterThan(20);
  expect(entries.filter((e) => e?.howto).length).toBeGreaterThan(3);
  expect(entries.some((e) => e?.status === 'pending' && e.mine)).toBe(true);
  // A built-in name or alias and a second spelling lose; an approved entry replaces the pending one.
  const merged = c.merged.map((e) => e.name);
  expect(merged).not.toContain('RDL');
  expect(c.merged.filter((e) => e.name.toLowerCase() === 'synthetic pull')).toEqual([{ name: 'Synthetic Pull', id: 'approved' }]);
  expect(c.search.some((s) => s.names.includes('Synthetic press') === false && s.names.includes('synthetic press'))).toBe(true);
  expect(c.swaps.find((s) => s.name === 'bench press')!.names.length).toBeGreaterThan(5);
  expect(c.muscles.unknown.names).toContain('Synthetic mystery');
  expect(c.done.some((d) => d.done.length === 3)).toBe(true);
  expect(c.done.some((d) => d.known !== null && d.done.length === 0)).toBe(true);
});

// The phone's rules, from the bundled entries alone.
const key = (s: string): string => s.trim().toLowerCase().replace(/\s+/g, ' ');
const spaced = (s: string): string => ` ${s.replace(/-/g, ' ')} `;
const groups = (ms: string[]): string[] => [...new Set(ms.flatMap((m) => (m === 'shoulders' ? ['front delts', 'side delts', 'rear delts'] : [m])))];

function find(name: string, entries: BundledEntry[]): BundledEntry | undefined {
  const k = key(name);
  if (!k) return undefined;
  return entries.find((x) => key(x.name) === k) ?? entries.find((x) => x.aliases?.some((a) => key(a) === k));
}

function search(query: string, entries: BundledEntry[], limit: number): string[] {
  const q = key(query);
  if (!q) return [];
  const words = q.split(' ');
  const scored: [number, BundledEntry][] = [];
  for (const x of entries) {
    let best = Infinity;
    [x.name, ...(x.aliases ?? []), ...(x.related ?? [])].map(key).forEach((n, i) => {
      if (!words.every((w) => n.includes(w))) return;
      const s = n === q ? 0 : spaced(n).includes(spaced(q)) ? 1 : n.startsWith(q) ? 2 : n.split(/[ -]/).some((p) => p.startsWith(words[0]!)) ? 3 : 4;
      best = Math.min(best, s * 2 + (i === 0 ? 0 : 1));
    });
    if (best < Infinity) scored.push([best, x]);
  }
  const common = (x: BundledEntry) => (x.curated ? 0 : 1);
  return scored
    .sort((a, b) => a[0] - b[0] || common(a[1]) - common(b[1]) || a[1].name.length - b[1].name.length || a[1].rank - b[1].rank)
    .slice(0, limit)
    .map(([, x]) => x.name);
}

function swaps(name: string, entries: BundledEntry[]): string[] {
  const self = find(name, entries);
  if (!self || self.muscles.length === 0) return [];
  const main = groups(self.muscles.slice(0, self.mains ?? 1));
  const all = groups(self.muscles);
  return entries
    .filter((x) => x !== self && x.metric === self.metric && !x.plyometric === !self.plyometric && groups(x.muscles).some((m) => main.includes(m)))
    .map((x): [number, number, BundledEntry] => {
      const theirs = groups(x.muscles.slice(0, x.mains ?? 1));
      return [
        theirs.filter((m) => main.includes(m)).length / Math.max(theirs.length, main.length),
        (x.curated ? 2 : 0) + groups(x.muscles).filter((m) => all.includes(m)).length * 2 + x.equipment.filter((q) => self.equipment.includes(q)).length,
        x,
      ];
    })
    .sort((a, b) => b[0] - a[0] || b[1] - a[1] || a[2].rank - b[2].rank)
    .slice(0, 5)
    .map(([, , x]) => x.name);
}

// Exhaustive catalog searches can exceed five seconds alongside the full parallel suite.
it('the bundled file alone gives the web answers for every name, alias and related name', { timeout: 15_000 }, () => {
  const entries = bundledEntries();
  const names = (xs: { name: string }[]) => xs.map((x) => x.name);
  const typed = BUILT_IN.flatMap((x) => [x.name, ...(x.aliases ?? []), ...(x.related ?? [])]);
  for (const t of [...typed, ...cases().search.map((s) => s.query)]) {
    expect(find(t, entries)?.name, `find ${t}`).toBe(findInLibrary(t, BUILT_IN)?.name);
    expect(search(t, entries, 6), `search ${t}`).toEqual(names(searchLibrary(t, BUILT_IN, 6)));
    expect(search(t.slice(0, 4), entries, 50), `search ${t.slice(0, 4)}`).toEqual(names(searchLibrary(t.slice(0, 4), BUILT_IN, 50)));
    expect(swaps(t, entries), `swaps ${t}`).toEqual(names(similarTo(t, BUILT_IN)));
  }
});

// Pack only the absolute move and quadratic coordinates used by the shipped art.
// Fail on a new SVG command rather than silently drawing a different outline.
it('keeps native body curves, hit points and group order in sync with the web', async () => {
  const { BODY, HEAD, SHIN, SHAPES } = await import('../../src/ui/bodyPaths');
  const { DRAWN } = await import('../../src/domain/bodyMap');
  function curve(path: string) {
    expect(path).toMatch(/^M[\d.]+ [\d.]+(Q[\d.]+ [\d.]+ [\d.]+ [\d.]+)+Z$/);
    return path.slice(1, -1).split(/[ Q]/).map(Number);
  }
  const path = resolve('ios/WorkoutGuy/body-map.json');
  const packed = { groups: DRAWN, body: curve(BODY), head: curve(HEAD), shin: curve(SHIN),
    shapes: SHAPES.map(({ d, ...shape }) => ({ ...shape, curve: curve(d) })) };
  if (WRITE) writeFileSync(path, JSON.stringify(packed) + '\n');
  expect(JSON.parse(readFileSync(path, 'utf8'))).toEqual(packed);
});
