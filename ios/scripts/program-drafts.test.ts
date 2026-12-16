import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { db } from '../../src/db/db';
import {
  addDay, addExercise, addWeek, copyProgram, createProgram, deleteProgram, finishDraft, listDrafts,
  listPrograms, regenerate, removeLastWeek, setGoalOverride, updateProgram,
} from '../../src/db/repo';
import { BUILTIN_TEMPLATES, createFromTemplate } from '../../src/db/templates';
import { parseBackup, type Backup } from '../../src/domain/backup';
import { planIdFor } from '../../src/domain/ids';
import { phoneSnapshot } from '../../src/sync/backup';
import type { Day, Exercise, Program, ProgramState, SetPlan } from '../../src/domain/types';

const dir = process.env.DRAFT_REPLAY_DIR;

// The two stores allocate their own IDs and timestamps. Compare all fields
// of the structure and state rows, including removed plans, by logical slot.
function normalized(file: Backup) {
  const rows = file.spaces[0]!.records;
  const programs = rows.programs as Program[];
  const days = rows.days as Day[];
  const exercises = rows.exercises as Exercise[];
  const program = (id: string) => programs.find(p => p.id === id)!.name;
  const day = (id: string) => days.find(d => d.id === id)!;
  const exercise = (id: string) => exercises.find(e => e.id === id)!;
  const byKey = new Map<string, object>();
  function add(key: string, value: object) {
    if (byKey.has(key)) throw new Error('Duplicate ' + key);
    byKey.set(key, value);
  }
  for (const { id, createdAt, updatedAt, deletedAt, ...p } of programs)
    add('program/' + p.name, { ...p, deleted: deletedAt !== undefined });
  for (const { id, createdAt, updatedAt, programId, ...d } of days)
    add(program(programId) + '/day/' + d.order, d);
  for (const { id, createdAt, updatedAt, programId, dayId, ...e } of exercises) {
    expect(day(dayId).programId).toBe(programId);
    add([program(programId), 'exercise', day(dayId).order, e.order].join('/'), e);
  }
  for (const { id, createdAt, updatedAt, programId, exerciseId, deletedAt, ...s } of rows.setPlans as SetPlan[]) {
    const e = exercise(exerciseId);
    expect(e.programId).toBe(programId);
    expect(id).toBe(planIdFor(exerciseId, s.week, s.setNumber));
    add([program(programId), 'plan', day(e.dayId).order, e.order, s.week, s.setNumber].join('/'),
        { ...s, deleted: deletedAt !== undefined });
  }
  for (const { id, createdAt, updatedAt, programId, ...state } of rows.programStates as ProgramState[]) {
    expect(id).toBe(programId);
    add('state/' + program(programId), state);
  }
  expect(rows.setLogs).toEqual([]);
  expect(rows.workouts).toEqual([]);
  return Object.fromEntries(byKey);
}

async function compare(name: string) {
  const native = JSON.parse(readFileSync(join(dir!, name + '.json'), 'utf8'));
  const parsed = parseBackup(native, Date.now());
  expect(parsed.backup).toEqual(native);
  expect(normalized(native)).toEqual(normalized(JSON.parse(JSON.stringify(await phoneSnapshot(db)))));
}

it.skipIf(!dir)('matches native waiting and completed drafts against real offline repository operations', async () => {
  await db.delete();
  await db.open();
  try {
    const builtin = BUILTIN_TEMPLATES[0]!;
    const base = await createFromTemplate(builtin, builtin.name, { draft: true });
    await finishDraft(base, true);
    const scratch = await createProgram({ name: 'home block', weeks: 4, isTemplate: false, draft: true });
    await addDay(scratch, 'full body', 'strength');
    expect((await listDrafts()).map(p => p.id)).toEqual([scratch]);
    await compare('waiting');
    await finishDraft(scratch, false);
    const summer = await createFromTemplate(builtin, builtin.name, { draft: true, unit: 'kg' });
    await updateProgram(summer, { name: 'summer block' });
    await removeLastWeek(summer);
    await finishDraft(summer, true);
    const maybe = await createProgram({ name: 'maybe later', weeks: 6, isTemplate: false, draft: true });
    await deleteProgram(maybe);
    expect(await listDrafts()).toEqual([]);
    expect((await listPrograms()).filter(e => e.status === 'active').map(e => e.program.id)).toEqual([summer]);
    await compare('completed');
  } finally {
    await db.delete();
  }
});

it.skipIf(!dir)('copies and extends a saved template while keeping its source intact', async () => {
  await db.delete();
  await db.open();
  try {
    const source = await createProgram({ name: 'Source', type: 'cardio', weeks: 2, isTemplate: true });
    const day = await addDay(source, 'Pull', 'cardio');
    const input = {
      name: 'Row', metric: 'weight_reps', repRange: '8-12', defaultSets: 1, startWeight: 20, restSeconds: 0,
      progression: { type: 'double_progression', unit: 'kg', increment: 2.5 },
    } as const;
    const row = await addExercise(day, input);
    await setGoalOverride(planIdFor(row, 1, 1), { weight: 50, reps: 9 }, 'future');
    await db.exercises.update(row, { weekSetCounts: { 2: 2 }, supersetId: 'pair' });
    const temporary = await addExercise(day, input);
    await db.exercises.update(temporary, { activeUntilWeek: 1 });
    await regenerate(source);
    const saved = { ...(await db.programs.get(source))!, endedAt: 90, tags: ['test'], future: true };
    await db.programs.put(saved);
    const copy = await copyProgram(source, { name: 'Copy', isTemplate: false, draft: true });
    await addWeek(copy);
    expect((await listDrafts()).map(p => p.id)).toEqual([copy]);
    await compare('saved');
  } finally {
    await db.delete();
  }
});
