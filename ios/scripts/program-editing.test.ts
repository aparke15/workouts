import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { db } from '../../src/db/db';
import {
  addCycles, addWeek, archiveExercise, changeSetCount, loadProgram, logSet, regenerate, removeLastWeek, reorder,
  restoreExercise, setGoalOverride, setProgramTags, updateDay, updateProgram,
} from '../../src/db/repo';
import { parseBackup } from '../../src/domain/backup';
import { RECORD_KINDS } from '../../src/domain/kinds';
import { dayHasWork, isDayComplete } from '../../src/domain/progress';
import { isProgramComplete } from '../../src/domain/programState';

const dir = process.env.PROGRAM_EDIT_REPLAY_DIR;
const read = (file: string) => JSON.parse(readFileSync(join(dir!, file + '.json'), 'utf8'));

async function seed() {
  if (dir) {
    const input = read('input');
    const file = parseBackup(input, Date.now()).backup;
    expect(file).toEqual(input);
    for (const kind of RECORD_KINDS) await db.recordTable(kind).bulkPut(file!.spaces[0]!.records[kind] ?? []);
    return;
  }
  // Run the same web checks on desktop even without a Swift build.
  const base = { createdAt: 100, updatedAt: 100 };
  await db.programs.add({ ...base, id: 'p', name: 'Block', weeks: 2, notes: '', isTemplate: false });
  await db.programStates.add({ ...base, id: 'p', programId: 'p', status: 'active' });
  await db.days.bulkAdd([
    { ...base, id: 'a', programId: 'p', name: 'Lift', order: 0, type: 'strength' },
    { ...base, id: 'b', programId: 'p', name: 'Pull', order: 1, type: 'strength' },
  ]);
  for (const name of ['Press', 'Curl', 'Row']) {
    await db.exercises.add({
      ...base, id: name, name, programId: 'p', dayId: name === 'Row' ? 'b' : 'a', order: name === 'Curl' ? 1 : 0,
      metric: 'weight_reps', progression: { type: 'double_progression', unit: 'kg', increment: 2 },
      repRange: '8-12', startWeight: 20, defaultSets: 1, weekSetCounts: name === 'Press' ? { 2: 2 } : {},
      activeFromWeek: 1, restSeconds: 0,
    });
  }
  await regenerate('p');
  await setGoalOverride('Row:w2:s1', { weight: 45, reps: 8 }, 'future');
  for (const name of ['Press', 'Curl', 'Row']) await logSet(name + ':w1:s1', { weight: 20, reps: 12 });
}

async function observe() {
  const full = (await loadProgram('p'))!;
  const p = full.program;
  const weeks = Array.from({ length: p.weeks }, (_, i) => i + 1);
  const done = weeks.filter(w => full.days.some(d => dayHasWork(full, d.id, w)) && full.days.every(d => isDayComplete(full, d.id, w)));
  const days = [...full.days].sort((a, b) => a.order - b.order).map(d => [
    d.name, d.type, d.notes ?? null,
    full.exercises.filter(e => e.dayId === d.id).sort((a, b) => a.order - b.order).map(e => e.name),
  ]);
  const plans = full.plans.map(s => [s.id, s.goalWeight ?? null, s.goalReps ?? null, s.override ?? null]).sort();
  const logs = (await db.setLogs.toArray()).map(l => [l.setPlanId, l.actualWeight, l.actualReps]).sort();
  return { name: p.name, notes: p.notes, tags: p.tags ?? null, weeks: p.weeks, cycle: p.cycleWeeks ?? null,
    week: full.currentWeek, done, days, plans, logs, counts: (await db.exercises.get('Press'))!.weekSetCounts };
}

it('replays program edits, carried set counts and hidden history from SQLite in IndexedDB', async () => {
  await db.delete();
  await db.open();
  await seed();
  const results = [await observe()];
  await updateProgram('p', { name: 'Summer', notes: 'Slow tempo\nKeep one in reserve.' });
  await setProgramTags('p', ['  Home\ufeff gym  ', 'HOME GYM', '   ', 'Base']);
  await updateDay('a', { name: 'Push', type: 'cardio', notes: 'Warm up' });
  await reorder('exercises', ['Curl', 'Press']);
  await reorder('days', ['b', 'a']);
  results.push(await observe());
  for (const action of [
    () => addCycles('p', 2), () => addCycles('p', 1), () => addWeek('p'), () => removeLastWeek('p'),
    () => archiveExercise('Press'), () => restoreExercise('Press'),
  ]) {
    await action();
    results.push(await observe());
  }
  expect(results.map(r => r.weeks)).toEqual([2, 2, 6, 8, 9, 8, 8, 8]);
  expect(results.map(r => r.done)).toEqual(Array(8).fill([1]));
  expect(results[1]!.tags).toEqual(['home gym', 'base']);
  expect(results[4]!.counts).toEqual({ 2: 2, 4: 2, 6: 2, 8: 2, 9: 2 });
  expect(results[6]!.plans.some(([id]) => id === 'Press:w1:s1')).toBe(false);
  expect(results[7]!.logs).toHaveLength(3);
  expect(results[7]!).toEqual(results[5]);
  if (dir) expect(results).toEqual(read('results'));
});

it('retains a customised count when reopening an earlier cycle with all its slots still present', async () => {
  await db.delete();
  await db.open();
  await seed();
  await addCycles('p', 1);
  await changeSetCount('Press', 4, 1, 'week');
  expect((await observe()).counts).toEqual({ 2: 2, 4: 3 });
  await removeLastWeek('p');
  await removeLastWeek('p');
  await addCycles('p', 1);
  expect((await observe()).counts).toEqual({ 2: 2, 4: 3 });
  expect((await loadProgram('p'))!.plans.filter(s => s.week === 4 && s.exerciseId === 'Press')).toHaveLength(3);
});

it('offers a new cycle after finishing the last week even with an earlier one open', async () => {
  await db.delete();
  await db.open();
  await seed();
  await addWeek('p');
  const open = (await loadProgram('p'))!;
  expect(isProgramComplete(open)).toBe(false);
  for (const plan of open.plans.filter(p => p.week === 3)) await logSet(plan.id, { weight: 20, reps: 10 });
  const finished = (await loadProgram('p'))!;
  expect(finished.currentWeek).toBe(2);
  expect(isProgramComplete(finished)).toBe(true);
  await addCycles('p', 1);
  expect(isProgramComplete((await loadProgram('p'))!)).toBe(false);
});
