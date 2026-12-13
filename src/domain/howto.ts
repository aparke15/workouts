import { LIMITS, isObj } from './checks';
import { findInLibrary, libraryKey, type LibraryEntry, type SharedEntry } from './library';

/*
 * Exercise how-tos: short, generic instructions per catalog exercise (setup, steps, cues, mistakes).
 * Built-in how-tos live in src/data/howtos/howtos.json and are loaded lazily in the UI so they
 * stay out of the main bundle. Muscles come from the library entry, not duplicated here.
 */

export const HOWTO_FORMAT = 'workout-guy/howtos@1';

export const HOWTO_LIMITS = {
  line: 120,
  setup: 3,
  steps: 5,
  cues: 4,
  mistakes: 3,
  total: 1200,
} as const;

export const HOWTO_SECTIONS = ['setup', 'steps', 'cues', 'mistakes'] as const;
export type HowToSection = (typeof HOWTO_SECTIONS)[number];

export interface HowTo {
  setup: string[];
  steps: string[];
  cues: string[];
  mistakes: string[];
}

export interface HowToFile {
  format: typeof HOWTO_FORMAT;
  howtos: Record<string, HowTo>;
}

// ASCII control characters (including newlines and tabs) and URL-like tokens.
const CONTROL_CHAR = /[\x00-\x1f\x7f]/;
const HAS_URL = /(:\/\/|\bwww\.)/i;

function cleanSection(raw: unknown, max: number): string[] | undefined {
  if (raw === undefined) return [];
  if (!Array.isArray(raw) || raw.length > max) return undefined;
  const out: string[] = [];
  for (const item of raw) {
    if (typeof item !== 'string') return undefined;
    const line = item.trim();
    if (line.length === 0 || line.length > HOWTO_LIMITS.line) return undefined;
    if (CONTROL_CHAR.test(line) || HAS_URL.test(line)) return undefined;
    out.push(line);
  }
  return out;
}

/** Validates and normalizes a how-to object; returns undefined if empty or outside limits. */
export function parseHowTo(raw: unknown): HowTo | undefined {
  if (!isObj(raw)) return undefined;
  const setup = cleanSection(raw['setup'], HOWTO_LIMITS.setup);
  const steps = cleanSection(raw['steps'], HOWTO_LIMITS.steps);
  const cues = cleanSection(raw['cues'], HOWTO_LIMITS.cues);
  const mistakes = cleanSection(raw['mistakes'], HOWTO_LIMITS.mistakes);
  if (!setup || !steps || !cues || !mistakes) return undefined;
  const total = [...setup, ...steps, ...cues, ...mistakes].reduce((sum, l) => sum + l.length, 0);
  if (total === 0 || total > HOWTO_LIMITS.total) return undefined;
  return { setup, steps, cues, mistakes };
}

/**
 * The canonical library key for looking up a how-to. Exact names and aliases resolve
 * ("rdl" → "romanian deadlift"); related names and free-text names do not.
 */
export function howToKey(name: string, entries: (LibraryEntry | SharedEntry)[]): string | undefined {
  const match = findInLibrary(name, entries);
  return match ? libraryKey(match.name) : undefined;
}

/** Formats a how-to's cues as starting exercise notes (one per line, within the notes limit). */
export function cuesAsNotes(h: HowTo): string {
  return h.cues.join('\n').slice(0, LIMITS.exerciseNote);
}

/** Outbound video search URL for a built-in catalog exercise name (never call on user text). */
export const demoUrl = (catalogName: string): string =>
  `https://www.youtube.com/results?search_query=${encodeURIComponent(`${catalogName.trim()} exercise form`)}`;

/** One entry per line, sorted by key: readable diffs and compact file size. */
export function serializeHowTos(howtos: Record<string, HowTo>): string {
  const keys = Object.keys(howtos).sort((a, b) => a.localeCompare(b));
  const lines = keys.map((k) => `    ${JSON.stringify(k)}: ${JSON.stringify(howtos[k])}`);
  return `{\n  "format": ${JSON.stringify(HOWTO_FORMAT)},\n  "howtos": {\n${lines.join(',\n')}\n  }\n}\n`;
}

export type HowToDraft = Record<HowToSection, string>;

export const emptyHowToDraft = (): HowToDraft => ({ setup: '', steps: '', cues: '', mistakes: '' });

export const howToToDraft = (h?: HowTo): HowToDraft => ({
  setup: h?.setup.join('\n') ?? '',
  steps: h?.steps.join('\n') ?? '',
  cues: h?.cues.join('\n') ?? '',
  mistakes: h?.mistakes.join('\n') ?? '',
});

export const draftLines = (text: string): string[] =>
  text
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean);

/** Validates four newline-separated textareas into a HowTo (undefined when blank, or an error message). */
export function parseHowToDraft(draft: HowToDraft): { howto?: HowTo; error?: string; total: number } {
  const setup = draftLines(draft.setup);
  const steps = draftLines(draft.steps);
  const cues = draftLines(draft.cues);
  const mistakes = draftLines(draft.mistakes);
  const all = [...setup, ...steps, ...cues, ...mistakes];
  const total = all.reduce((s, l) => s + l.length, 0);
  if (total === 0) return { total: 0 };
  if (setup.length > HOWTO_LIMITS.setup) return { error: `set up: at most ${HOWTO_LIMITS.setup} lines`, total };
  if (steps.length > HOWTO_LIMITS.steps) return { error: `do it: at most ${HOWTO_LIMITS.steps} lines`, total };
  if (cues.length > HOWTO_LIMITS.cues) return { error: `cues: at most ${HOWTO_LIMITS.cues} lines`, total };
  if (mistakes.length > HOWTO_LIMITS.mistakes) return { error: `mistakes: at most ${HOWTO_LIMITS.mistakes} lines`, total };
  if (all.some((l) => l.length > HOWTO_LIMITS.line)) return { error: `each line must be ${HOWTO_LIMITS.line} characters or fewer`, total };
  if (all.some((l) => CONTROL_CHAR.test(l))) return { error: 'plain text only', total };
  if (all.some((l) => HAS_URL.test(l))) return { error: 'no links in how-tos', total };
  if (total > HOWTO_LIMITS.total) return { error: `at most ${HOWTO_LIMITS.total} characters in all`, total };
  return { howto: { setup, steps, cues, mistakes }, total };
}
