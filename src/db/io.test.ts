import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import type { RecordKind } from '../domain/kinds';
import type { BaseRecord } from '../domain/types';
import { db } from './db';
import { EXPORTED_KINDS, exportProgram, importProgram, parseExport } from './io';

/*
 * One program with a row of every exported kind, each pointing at the others. The ids are
 * deliberately not the slot ids, so the import's slot ids show up as new ids.
 */
const at = { createdAt: 5, updatedAt: 5 };
const ROWS: Record<string, Record<string, unknown>> = {
  programs: { id: 'p', name: 'block', weeks: 4, notes: '', isTemplate: false, draft: true, ...at },
  days: { id: 'd', programId: 'p', name: 'push', order: 0, type: 'strength', ...at },
  exercises: {
    id: 'e',
    programId: 'p',
    dayId: 'd',
    name: 'press',
    order: 0,
    metric: 'weight_reps',
    repRange: '8-12',
    defaultSets: 1,
    progression: { type: 'none', increment: 0, unit: 'lb' },
    restSeconds: 60,
    weekSetCounts: {},
    activeFromWeek: 1,
    ...at,
  },
  setPlans: { id: 's', programId: 'p', exerciseId: 'e', week: 1, setNumber: 1, goalWeight: 50, ...at },
  setLogs: { id: 'l', programId: 'p', exerciseId: 'e', setPlanId: 's', week: 1, date: 7, done: true, actualWeight: 50, actualReps: 9, ...at },
  exerciseNotes: { id: 'n', programId: 'p', exerciseId: 'e', week: 1, text: 'heavy', ...at },
  noteReplies: { id: 'r', programId: 'p', exerciseId: 'e', week: 1, text: 'nice', ...at },
  workouts: { id: 'w', programId: 'p', dayId: 'd', week: 1, startedAt: 100, endedAt: 4000, activeMs: 3500, ...at },
};

/** The fields that point at another row in the file, and the kind they point at. */
const REFS: Partial<Record<RecordKind, Record<string, RecordKind>>> = {
  exercises: { dayId: 'days' },
  setPlans: { exerciseId: 'exercises' },
  setLogs: { exerciseId: 'exercises', setPlanId: 'setPlans' },
  exerciseNotes: { exerciseId: 'exercises' },
  noteReplies: { exerciseId: 'exercises' },
  workouts: { dayId: 'days' },
};

/** What an import doesn't keep as it was: ids (and references), timestamps, the draft flag. */
const kept = (kind: RecordKind, r: Record<string, unknown>) => {
  const out = { ...r };
  for (const f of ['id', 'programId', 'createdAt', 'updatedAt', 'draft', 'dirty', ...Object.keys(REFS[kind] ?? {})]) delete out[f];
  return out;
};

const rowsOf = async (kind: RecordKind, programId: string): Promise<Record<string, unknown>[]> =>
  (kind === 'programs' ? [await db.programs.get(programId)] : await db.recordTable(kind).where('programId').equals(programId).toArray()) as unknown as Record<string, unknown>[];

/** A file as it would be saved and read back. */
const roundTrip = async () => parseExport(JSON.parse(JSON.stringify(await exportProgram('p'))));

beforeEach(async () => {
  await db.delete();
  await db.open();
  for (const k of EXPORTED_KINDS) await db.recordTable(k).add(ROWS[k] as unknown as BaseRecord);
});

describe('a program export, imported', () => {
  it('brings back a row of every exported kind with its fields, under new ids, its references following', async () => {
    const pid = await importProgram(await roundTrip());
    expect(pid).not.toBe('p');
    const imported = new Map<RecordKind, Record<string, unknown>>();
    for (const k of EXPORTED_KINDS) {
      const rows = await rowsOf(k, pid);
      expect(rows, k).toHaveLength(1);
      const row = rows[0]!;
      expect(row['id'], k).not.toBe(ROWS[k]!['id']);
      if (k !== 'programs') expect(row['programId'], k).toBe(pid);
      expect(kept(k, row), k).toEqual(kept(k, ROWS[k]!));
      imported.set(k, row);
    }
    for (const [k, refs] of Object.entries(REFS) as [RecordKind, Record<string, RecordKind>][]) {
      for (const [field, target] of Object.entries(refs)) expect(imported.get(k)![field], `${k}.${field}`).toBe(imported.get(target)!['id']);
    }
    expect('draft' in imported.get('programs')!).toBe(false);
  });

  it('imports a file from before finished workouts were exported', async () => {
    const { workouts: _, ...older } = await roundTrip();
    const pid = await importProgram(parseExport(older));
    expect(await rowsOf('workouts', pid)).toEqual([]);
    expect(await rowsOf('setLogs', pid)).toHaveLength(1);
  });
});
