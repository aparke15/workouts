import 'fake-indexeddb/auto';
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it, vi } from 'vitest';
import { canonicalJson } from './canonical';
import { errorOf, idAt, recordedForm, runOp, snapshotRows, withCaseEnvironment, type Action, type Checkpoint, type Rows } from './harness';
import type { StepContext } from './ops';

/*
 * Replays the committed parity fixtures against the web code, from the JSON alone: no case
 * definition and no generator state. For each case it sets the zone, an empty database and the id
 * counter, then for each step sets the clock to the step's `at`, runs the operation from its
 * committed arguments (references to earlier steps' committed results resolved) and checks the
 * result or error and the ids drawn; it checks the rows after setup, at each checkpoint and at
 * the end. This is what a native client's own test runner does with the same files.
 */

const DIR = join(resolve(dirname(fileURLToPath(import.meta.url)), '../..'), 'fixtures', 'parity', 'v2', 'cases');

interface CaseFile {
  name: string;
  zone: string;
  clock: { start: { ms: number } };
  setup: Action[];
  actions: Action[];
  initial: Rows;
  expected: Rows;
  checkpoints: Checkpoint[];
}

const files = readdirSync(DIR).filter((f) => f.endsWith('.json')).sort();

describe('parity fixtures replay from the committed JSON', () => {
  it('finds the case files', () => expect(files.length).toBeGreaterThan(0));

  for (const file of files) {
    it(
      file,
      async () => {
        const c = JSON.parse(readFileSync(join(DIR, file), 'utf8')) as CaseFile;
        let counter = 0;
        let drawn: string[] = [];
        await withCaseEnvironment(
          c.zone,
          () => {
            const id = idAt(++counter);
            drawn.push(id);
            return id;
          },
          async () => {
            vi.setSystemTime(c.clock.start.ms);
            const ctx: StepContext = { results: new Map(), undos: new Map() };
            const rows = async (what: string, want: Rows) => expect(canonicalJson(await snapshotRows()), `${c.name}: rows ${what}`).toBe(canonicalJson(want));
            if (c.setup.length === 0) await rows('after setup (initial)', c.initial);
            const steps = [...c.setup, ...c.actions];
            steps.forEach((a, i) => expect(a.step, `${c.name}: step numbering`).toBe(i + 1));
            for (const a of steps) {
              vi.setSystemTime(a.at);
              drawn = [];
              let result: unknown;
              let error: unknown;
              try {
                result = recordedForm(await runOp(a.op, a.args, ctx, a.step));
              } catch (e) {
                error = errorOf(e);
              }
              const where = `${c.name} step ${a.step} ${a.op}`;
              if (a.error) expect(error, `${where}: error`).toEqual(a.error);
              else {
                expect(error, `${where}: threw`).toBeUndefined();
                expect(canonicalJson(result), `${where}: result`).toBe(canonicalJson(a.result));
                ctx.results.set(a.step, a.result);
              }
              expect(drawn, `${where}: ids drawn`).toEqual(a.ids);
              if (a.step === c.setup.length) await rows('after setup (initial)', c.initial);
              for (const cp of c.checkpoints.filter((x) => x.afterStep === a.step)) await rows(`at checkpoint "${cp.label}"`, cp.rows);
            }
            await rows('at the end (expected)', c.expected);
          },
        );
      },
      120_000,
    );
  }
});
