import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { expect, it } from 'vitest';
import { FIXTURES, OPS_END, OPS_START, README, VERSION_DIR, blockOf, generate, liveSource, liveTree, withBlock, type Generated, type Source } from './generate';

/*
 * The parity fixtures (fixtures/parity/README.md). With PARITY_WRITE=1 (pnpm parity:fixtures)
 * this writes them; otherwise (pnpm parity:check, pnpm test) it generates them again into a
 * temporary directory, twice, and fails on any byte that differs from what's committed, any
 * record kind or journey left uncovered, or a README journey table out of date.
 */

const WRITE = process.env['PARITY_WRITE'] === '1';
const TIMEOUT = 600_000;

function listFiles(dir: string): string[] {
  const out: string[] = [];
  const walk = (d: string) => {
    for (const e of readdirSync(d, { withFileTypes: true })) {
      const p = join(d, e.name);
      if (e.isDirectory()) walk(p);
      else out.push(relative(dir, p).split('\\').join('/'));
    }
  };
  walk(dir);
  return out.sort();
}

function writeAll(dir: string, g: Generated): void {
  for (const [path, text] of g.files) {
    const p = join(dir, path);
    mkdirSync(dirname(p), { recursive: true });
    writeFileSync(p, text);
  }
}

/** Every difference between two fixture trees (paths under `VERSION_DIR`), with the first differing line of each file. */
function differences(expectedDir: string, actualDir: string): string[] {
  const read = (d: string) => {
    try {
      return listFiles(join(d, VERSION_DIR));
    } catch {
      return [];
    }
  };
  const a = read(expectedDir);
  const b = read(actualDir);
  const out: string[] = [];
  for (const f of a) if (!b.includes(f)) out.push(`${f}: committed but no longer generated`);
  for (const f of b) if (!a.includes(f)) out.push(`${f}: generated but not committed`);
  for (const f of a.filter((x) => b.includes(x))) {
    const x = readFileSync(join(expectedDir, VERSION_DIR, f));
    const y = readFileSync(join(actualDir, VERSION_DIR, f));
    if (x.equals(y)) continue;
    const xl = x.toString('utf8').split('\n');
    const yl = y.toString('utf8').split('\n');
    const i = xl.findIndex((l, n) => l !== yl[n]);
    const at = i < 0 ? yl.length : i;
    out.push(`${f}: line ${at + 1}\n  committed: ${xl[at] ?? '(end of file)'}\n  generated: ${yl[at] ?? '(end of file)'}`);
  }
  return out;
}

it.runIf(WRITE)(
  'writes the parity fixtures',
  async () => {
    const g = await generate(liveSource());
    expect(g.problems, 'coverage').toEqual([]);
    rmSync(join(FIXTURES, VERSION_DIR), { recursive: true, force: true });
    writeAll(FIXTURES, g);
    writeFileSync(README, withBlock(withBlock(readFileSync(README, 'utf8'), g.readmeBlock), g.opsBlock, OPS_START, OPS_END));
  },
  TIMEOUT,
);

it.runIf(!WRITE)(
  'the committed parity fixtures match a fresh generation, twice, and cover every kind and journey',
  async () => {
    const manifest = JSON.parse(readFileSync(join(FIXTURES, VERSION_DIR, 'manifest.json'), 'utf8')) as { source: Source };
    // Generated against the source the committed files name, so a change to src/ that changes
    // nothing they hold isn't drift; one that does is.
    const source = manifest.source;
    const tree = liveTree();
    if (tree && tree !== source.tree) console.info(`parity: src/ (tree ${tree}) has changed since the fixtures were generated (tree ${source.tree}); checking they still hold`);
    const tmp = mkdtempSync(join(tmpdir(), 'parity-'));
    try {
      const first = await generate(source);
      writeAll(join(tmp, 'a'), first);
      const second = await generate(source);
      writeAll(join(tmp, 'b'), second);
      expect(differences(join(tmp, 'a'), join(tmp, 'b')), 'two generations in a row differ: something in the cases is not deterministic').toEqual([]);
      expect(first.problems, 'coverage').toEqual([]);
      const drift = differences(FIXTURES, join(tmp, 'a'));
      expect(drift, 'the web code no longer produces the committed fixtures: review the change, then run pnpm parity:fixtures and commit the result').toEqual([]);
      expect(blockOf(readFileSync(README, 'utf8')), 'fixtures/parity/README.md journey table is out of date: run pnpm parity:fixtures').toBe(first.readmeBlock);
      expect(blockOf(readFileSync(README, 'utf8'), OPS_START, OPS_END), 'fixtures/parity/README.md operation table is out of date: run pnpm parity:fixtures').toBe(first.opsBlock);
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  },
  TIMEOUT,
);
