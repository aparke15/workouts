import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import {
  EXPORTED_KINDS, NOT_EXPORTED, exportProgram, importProgram, parseExport, type ProgramExport,
} from '../../src/db/io';
import { RECORD_KINDS, type RecordKind } from '../../src/domain/kinds';
import type { BaseRecord } from '../../src/domain/types';

// Two invocations with the real SQLite import/export in between. Only synthetic
// data and fake IndexedDB. Keep the seed independent of the Swift results.
const directory = process.env.B4_REPLAY_DIR;
if (!directory) throw new Error('Set B4_REPLAY_DIR as described in ios/README.md.');
const path = (name: string) => join(directory, name + '.json');
const now = 1_800_000_000_000;
type UUID = ReturnType<typeof crypto.randomUUID>;
const uuid = (n: number): UUID => ('00000000-0000-4000-8000-' + String(n).padStart(12, '0')) as UUID;
function rows(file: ProgramExport, kind: RecordKind): BaseRecord[] {
  if (kind === 'programs') return [file.program];
  if (kind === 'programStates') return [];
  return file[kind] ?? [];
}

async function seed() {
  await db.delete();
  await db.open();
  vi.useFakeTimers({ toFake: ['Date'], now });
  const fixture = JSON.parse(readFileSync('fixtures/parity/v2/cases/program-export-import.json', 'utf8'));
  const file = parseExport(fixture.actions[0].result);
  file.program.draft = true;
  file.exercises[0]!.replacedById = file.exercises[2]!.id;
  file.exercises[3]!.swapOf = file.exercises[4]!.id;
  // Put an archived plan before its live sibling and log against both.
  const live = file.setPlans[0]!;
  file.setPlans.unshift({ ...live, id: '000-archived', deletedAt: 10 });
  file.setLogs.unshift({ ...file.setLogs[0]!, id: '000-log', setPlanId: '000-archived' });
  Object.assign(file.days[0]!, { extra: { label: 'synthetic', nested: [1, null] } });
  for (const k of EXPORTED_KINDS) await db.recordTable(k).bulkAdd(structuredClone(rows(file, k)));
  await db.programStates.add({ id: file.program.id, programId: file.program.id, status: 'active', createdAt: 1, updatedAt: 1 });
  const original = await exportProgram(file.program.id);
  expect(original).toEqual({ ...file, exportedAt: new Date(now).toISOString() });
  return original;
}

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

it('accounts for all v1 space kinds', () => {
  expect([...EXPORTED_KINDS, ...Object.keys(NOT_EXPORTED)].sort()).toEqual([...RECORD_KINDS].sort());
  expect(NOT_EXPORTED).toEqual({ programStates: 'an imported program starts inactive' });
});

for (const name of ['complete', 'legacy']) {
  it(name + ' program through web and SQLite', async () => {
    const original = await seed();
    const file = { ...original };
    if (name === 'legacy') {
      delete file.exerciseNotes;
      delete file.noteReplies;
      delete file.workouts;
    }
    if (process.env.B4_STAGE === 'seed') {
      writeFileSync(path(name), JSON.stringify(file), { flag: 'wx' });
      return;
    }
    expect(parseExport(JSON.parse(readFileSync(path(name), 'utf8')))).toEqual(file);
    let counter = 100;
    vi.spyOn(crypto, 'randomUUID').mockImplementation(() => uuid(++counter));
    const imports = new Set<string>();
    for (const pass of [1, 2]) {
      vi.setSystemTime(now + pass);
      const id = await importProgram(parseExport(file));
      expect(imports.has(id)).toBe(false);
      imports.add(id);
      const swift = parseExport(JSON.parse(readFileSync(path(name + '-' + pass), 'utf8')));
      expect(await exportProgram(id)).toEqual(swift);
      expect(await db.programStates.get(id)).toBeUndefined();
      expect(swift.program.draft).toBeUndefined();
      for (const kind of EXPORTED_KINDS) {
        const records = rows(swift, kind);
        expect(records).toHaveLength(rows(file, kind).length);
        expect(records.every((r) => !('dirty' in r || 'pending' in r || 'refused' in r))).toBe(true);
      }
    }
    // Hand a native file back to the web importer as a third, independent program.
    const returned = parseExport(JSON.parse(readFileSync(path(name + '-2'), 'utf8')));
    const id = await importProgram(returned);
    expect(imports.has(id)).toBe(false);
    const again = await exportProgram(id);
    const archived = again.setPlans.find((p) => p.deletedAt === 10)!;
    const live = again.setPlans.find((p) => !p.deletedAt && p.exerciseId === archived.exerciseId
      && p.week === archived.week && p.setNumber === archived.setNumber)!;
    expect(live.id).toBe(live.exerciseId + ':w' + live.week + ':s' + live.setNumber);
    for (const plan of [archived, live]) expect(again.setLogs.some((l) => l.setPlanId === plan.id)).toBe(true);
    expect(await db.programStates.count()).toBe(1);
    vi.setSystemTime(now);
    expect(await exportProgram(file.program.id)).toEqual(original);
  });
}
