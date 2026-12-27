import 'fake-indexeddb/auto';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { ACCOUNT_KINDS, RECORD_KINDS } from '../../src/domain/kinds';
import { DIR, manifest, runStep, withPhone, type Fixture } from './harness';

// Like the Swift runner, consume only the committed JSON. No case definitions,
// server, clock, or conflict policy in the transport.
const files = readdirSync(DIR).filter((f) => f.endsWith('.json')).sort();
it('finds every replication transcript', () => {
  expect(manifest.version).toBe(1);
  expect(manifest.source).toMatch(/^(?!0{40}$)[0-9a-f]{40}$/);
  expect(files.length).toBeGreaterThan(0);
  expect(files).toEqual(Object.keys(manifest.steps).map((name) => name + '.json').sort());
});

for (const file of files) {
  it(`replays ${file}`, async () => {
    const fixture = JSON.parse(readFileSync(join(DIR, file), 'utf8')) as Fixture;
    expect(fixture.version).toBe(1);
    expect(fixture.name + '.json').toBe(file);
    expect(fixture.source).toBe(manifest.source);
    expect(fixture.steps.length).toBeGreaterThan(0);
    expect(fixture.steps).toHaveLength(manifest.steps[fixture.name]!);
    expect(fixture.registry).toEqual({ account: ACCOUNT_KINDS, space: RECORD_KINDS });
    await withPhone(fixture.name, async (d) => {
      for (const step of fixture.steps) {
        let index = 0;
        const actual = await runStep(d, fixture, step, async (request) => {
          const next = step.exchanges[index++];
          expect(request, `${step.label}, request ${index}`).toStrictEqual(next?.request);
          return next!;
        });
        expect(index, step.label).toBe(step.exchanges.length);
        expect(actual, step.label).toStrictEqual(step.expected);
      }
    });
  });
}
