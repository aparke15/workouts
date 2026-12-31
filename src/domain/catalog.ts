import exercisesCsv from '../data/exercises/exercises.json';
import gridView from '../data/exercises/grid-view.json';
import plyometrics from '../data/exercises/plyometrics.json';
import type { LibraryEntry } from './library';

/*
 * The imported part of the built-in catalog: exercise lists converted to the app's format by
 * scripts/import-exercises.ts, one JSON file per list in src/data/exercises. To add a list,
 * convert it and add its file here. Earlier files win over later ones, and the hand-written
 * entries in library.ts win over all of them. A test checks every entry is valid.
 */

export interface ExerciseFile {
  format: 'workout-guy/exercises@1';
  source: string;
  exercises: LibraryEntry[];
}

/** In priority order. */
export const SOURCES = [exercisesCsv, gridView, plyometrics] as ExerciseFile[];

/**
 * A loose key for spotting the same exercise under slightly different names: no case, spacing,
 * hyphens or punctuation, and no plural "s" ("Push Ups" = "push-up").
 */
export function looseKey(name: string): string {
  return name
    .toLowerCase()
    .replace(/-/g, ' ')
    .replace(/dumbbells/g, 'dumbbell')
    .replace(/[^\p{L}\p{N} ]/gu, '')
    .split(/\s+/)
    .filter(Boolean)
    .map((w) => (w.length >= 3 && w.endsWith('s') && !w.endsWith('ss') ? w.slice(0, -1) : w))
    .join('');
}

/**
 * The imported entries that add something: not the same as a hand-written entry or alias,
 * including with its equipment in front ("barbell deadlift" is "deadlift", done with a barbell),
 * not the same as an entry from an earlier file, and not another imported entry's alias.
 */
export function importedEntries(curated: LibraryEntry[], sources: ExerciseFile[] = SOURCES): LibraryEntry[] {
  const taken = new Set<string>();
  for (const c of curated) {
    for (const n of [c.name, ...(c.aliases ?? [])]) {
      taken.add(looseKey(n));
      for (const q of c.equipment) taken.add(looseKey(`${q} ${n}`));
    }
  }
  const aliasOf = new Map(sources.flatMap((f) => f.exercises.flatMap((x) => (x.aliases ?? []).map((a) => [looseKey(a), x.name] as const))));
  const out: LibraryEntry[] = [];
  for (const file of sources) {
    for (const x of file.exercises) {
      const k = looseKey(x.name);
      // An old spelling can have the same key as the entry it belongs to ("situp" and "sit-up").
      if (taken.has(k) || (aliasOf.get(k) ?? x.name) !== x.name) continue;
      taken.add(k);
      out.push({
        name: x.name,
        ...(x.aliases ? { aliases: x.aliases } : {}),
        metric: x.metric,
        muscles: x.muscles,
        ...(x.mains ? { mains: x.mains } : {}),
        equipment: x.equipment,
        ...(x.stretch ? { stretch: true } : {}),
        ...(x.plyometric ? { plyometric: x.plyometric } : {}),
      });
    }
  }
  return out;
}
