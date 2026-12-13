/*
 * Reports how-to coverage across the built-in exercise catalog, grouped by tier:
 *   1. curated (hand-written in src/domain/library.ts)
 *   2. in templates (used in src/db/templates.ts)
 *   3. rest (imported from src/data/exercises/*.json)
 *
 * Also lists any keys in src/data/howtos/howtos.json that don't belong to a built-in entry.
 * Runs on Node's built-in TypeScript support with Node built-ins only.
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

interface CatalogRow {
  name: string;
  aliases?: string[];
  equipment: string[];
}

interface HowToFile {
  format: string;
  howtos: Record<string, unknown>;
}

const root = join(import.meta.dirname, '..');
const libraryKey = (name: string): string => name.trim().toLowerCase().replace(/\s+/g, ' ');
const looseKey = (name: string): string =>
  name
    .toLowerCase()
    .replace(/-/g, ' ')
    .replace(/dumbbells/g, 'dumbbell')
    .replace(/[^\p{L}\p{N} ]/gu, '')
    .split(/\s+/)
    .filter(Boolean)
    .map((w) => (w.length >= 3 && w.endsWith('s') && !w.endsWith('ss') ? w.slice(0, -1) : w))
    .join('');

function readCurated(): CatalogRow[] {
  const src = readFileSync(join(root, 'src/domain/library.ts'), 'utf8');
  const start = src.indexOf('const CURATED');
  const end = src.indexOf('export const BUILT_IN');
  const block = src.slice(start, end);
  const rows: CatalogRow[] = [];
  for (const line of block.split('\n')) {
    const trimmed = line.trim();
    if (!trimmed.startsWith("e('")) continue;
    const nameMatch = trimmed.match(/^e\('([^']+)'/);
    if (!nameMatch) continue;
    // Extract array literals in order: main, others, equipment, aliases?, related?
    const arrays = [...trimmed.matchAll(/\[([^\]]*)\]/g)].map((m) =>
      [...m[1]!.matchAll(/'([^']+)'/g)].map((s) => s[1]!),
    );
    const equipment = arrays[2] ?? [];
    // Aliases is the 4th array unless undefined was passed before related.
    const afterEquip = trimmed.slice(trimmed.indexOf(']', trimmed.indexOf(']', trimmed.indexOf(']') + 1) + 1) + 1);
    const aliases = afterEquip.trimStart().startsWith(', undefined') ? undefined : arrays[3];
    rows.push({ name: nameMatch[1]!, equipment, aliases });
  }
  return rows;
}

function readImported(curated: CatalogRow[]): CatalogRow[] {
  const taken = new Set<string>();
  for (const c of curated) {
    for (const n of [c.name, ...(c.aliases ?? [])]) {
      taken.add(looseKey(n));
      for (const q of c.equipment) taken.add(looseKey(`${q} ${n}`));
    }
  }
  const files = ['src/data/exercises/exercises.json', 'src/data/exercises/grid-view.json'];
  const out: CatalogRow[] = [];
  for (const rel of files) {
    const data = JSON.parse(readFileSync(join(root, rel), 'utf8')) as { exercises: CatalogRow[] };
    for (const x of data.exercises) {
      const k = looseKey(x.name);
      if (taken.has(k)) continue;
      taken.add(k);
      out.push(x);
    }
  }
  return out;
}

function readTemplateNames(): Set<string> {
  const src = readFileSync(join(root, 'src/db/templates.ts'), 'utf8');
  const names = new Set<string>();
  for (const m of src.matchAll(/\b(?:lift|timed|reps|circuit)\('([^']+)'/g)) {
    names.add(libraryKey(m[1]!));
  }
  return names;
}

function main() {
  const curated = readCurated();
  const imported = readImported(curated);
  const all = [...curated, ...imported];
  const allKeys = new Set(all.map((e) => libraryKey(e.name)));
  const curatedKeys = new Set(curated.map((e) => libraryKey(e.name)));
  const templateNames = readTemplateNames();

  const howtoFile = JSON.parse(readFileSync(join(root, 'src/data/howtos/howtos.json'), 'utf8')) as HowToFile;
  const have = new Set(Object.keys(howtoFile.howtos));

  const missingCurated: string[] = [];
  const missingTemplates: string[] = [];
  const missingRest: string[] = [];

  for (const entry of all) {
    const k = libraryKey(entry.name);
    if (have.has(k)) continue;
    if (curatedKeys.has(k)) missingCurated.push(entry.name);
    else if (templateNames.has(k)) missingTemplates.push(entry.name);
    else missingRest.push(entry.name);
  }

  const orphanKeys = [...have].filter((k) => !allKeys.has(k)).sort();
  const covered = all.length - missingCurated.length - missingTemplates.length - missingRest.length;

  console.log(`how-to coverage: ${covered}/${all.length} (${((covered / all.length) * 100).toFixed(1)}%)`);
  console.log(`  curated:   ${curated.length - missingCurated.length}/${curated.length}`);
  console.log(`  imported:  ${imported.length - missingTemplates.length - missingRest.length}/${imported.length}`);

  if (missingCurated.length > 0) {
    console.log(`\nmissing curated (${missingCurated.length}):`);
    for (const n of missingCurated) console.log(`  - ${n}`);
  }
  if (missingTemplates.length > 0) {
    console.log(`\nmissing in templates (${missingTemplates.length}):`);
    for (const n of missingTemplates) console.log(`  - ${n}`);
  }
  if (missingRest.length > 0) {
    console.log(`\nmissing imported (${missingRest.length}, showing first 30):`);
    for (const n of missingRest.slice(0, 30)) console.log(`  - ${n}`);
    if (missingRest.length > 30) console.log(`  ... and ${missingRest.length - 30} more`);
  }
  if (orphanKeys.length > 0) {
    console.log(`\norphan keys not in catalog (${orphanKeys.length}):`);
    for (const k of orphanKeys) console.log(`  ! ${k}`);
    process.exitCode = 1;
  }
}

if (import.meta.main) main();
