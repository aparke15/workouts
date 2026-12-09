import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { copyProgram as copyForClient } from '../domain/programCopy';
import { db, newId } from './db';
import { exportProgram, importProgram, parseExport } from './io';
import { copyProgram, loadProgram, type FullProgram } from './repo';
import { swap } from './swap';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';

let pid = '';
let full: FullProgram;
const exNamed = (f: { exercises: { name: string; bar?: string; id: string }[] }, name: string) => f.exercises.find((e) => e.name === name)!;

beforeEach(async () => {
  await db.delete();
  await db.open();
  pid = await createFromTemplate(TEST_TEMPLATE, 'p');
  full = (await loadProgram(pid))!;
  await db.exercises.update(exNamed(full, 'overhead press').id, { bar: 'ez' });
  full = (await loadProgram(pid))!;
});

describe("an exercise's bar", () => {
  it('is copied, assigned and exported with the program', async () => {
    const copy = (await loadProgram(await copyProgram(pid, { name: 'copy', isTemplate: false })))!;
    expect(exNamed(copy, 'overhead press').bar).toBe('ez');

    const assigned = copyForClient(full, { name: 'for sam', into: 'client', weights: 'clear', now: 1, newId });
    expect(exNamed(assigned, 'overhead press').bar).toBe('ez');

    const file = parseExport(JSON.parse(JSON.stringify(await exportProgram(pid))));
    const imported = (await loadProgram(await importProgram(file)))!;
    expect(exNamed(imported, 'overhead press').bar).toBe('ez');
  });

  it('is left behind by a swap: the new exercise gets its own guess', async () => {
    const nid = await swap(exNamed(full, 'overhead press').id, 'push press');
    expect((await db.exercises.get(nid))!.bar).toBeUndefined();
  });
});
