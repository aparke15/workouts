import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { HOWTO_FORMAT, parseHowTo, serializeHowTos, type HowToFile } from './howto';
import { BUILT_IN, libraryKey } from './library';

const dataDir = new URL('../data/howtos/', import.meta.url);
const rawText = readFileSync(new URL('howtos.json', dataDir), 'utf8');
const file = JSON.parse(rawText) as HowToFile;

const builtInKeys = new Set(BUILT_IN.map((e) => libraryKey(e.name)));
const aliasKeys = new Set(BUILT_IN.flatMap((e) => (e.aliases ?? []).map(libraryKey)));

describe('built-in howtos.json', () => {
  it('uses the expected format and sorted one-entry-per-line serialization', () => {
    expect(file.format).toBe(HOWTO_FORMAT);
    expect(rawText).toBe(serializeHowTos(file.howtos));
  });

  it('has only canonical BUILT_IN keys (never aliases) and valid content for every entry', () => {
    for (const [key, raw] of Object.entries(file.howtos)) {
      expect(builtInKeys.has(key), `orphan key: ${key}`).toBe(true);
      expect(aliasKeys.has(key), `alias used as key: ${key}`).toBe(false);
      const parsed = parseHowTo(raw);
      expect(parsed, `invalid how-to: ${key}`).toBeDefined();
      expect(parsed!.setup.length, `${key} setup`).toBeGreaterThanOrEqual(1);
      expect(parsed!.steps.length, `${key} steps`).toBeGreaterThanOrEqual(2);
      expect(parsed!.cues.length, `${key} cues`).toBeGreaterThanOrEqual(2);
      expect(parsed!.mistakes.length, `${key} mistakes`).toBeGreaterThanOrEqual(1);
    }
  });

  it('covers every built-in catalog exercise', () => {
    const missing = [...builtInKeys].filter((k) => !(k in file.howtos));
    expect(missing).toEqual([]);
  });

  it('does not repeat the same line across too many how-tos', () => {
    const counts = new Map<string, number>();
    for (const h of Object.values(file.howtos)) {
      for (const line of [...h.setup, ...h.steps, ...h.cues, ...h.mistakes]) {
        const normalized = line.trim().toLowerCase();
        counts.set(normalized, (counts.get(normalized) ?? 0) + 1);
      }
    }
    const repeated = [...counts.entries()].filter(([, n]) => n > 3);
    expect(repeated).toEqual([]);
  });
});
