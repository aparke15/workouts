import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { BUILTIN_TEMPLATES, createFromTemplate, lift } from '../../src/db/templates';
import { WORKOUT_TEMPLATES } from '../../src/db/workoutTemplates';
import { startWorkoutTemplate } from '../../src/db/oneOff';
import { db } from '../../src/db/db';
import { addDay, addExercise, createProgram, logSet } from '../../src/db/repo';
import { startWeightRecommendations } from '../../src/db/startWeights';
import { estimateMinutes, liftsOf, minutesText } from '../../src/domain/templateInfo';
import { phoneSnapshot } from '../../src/sync/backup';
import { parseBackup, type Backup } from '../../src/domain/backup';
import { planIdFor } from '../../src/domain/ids';
import type { Day, Exercise, Program, SetPlan } from '../../src/domain/types';

// Regenerate with WRITE_IOS_TEMPLATES=1 pnpm exec vitest run --dir ios ios/scripts/builtin-templates.test.ts
const resource = 'ios/WorkoutKit/Sources/WorkoutDomain/Resources/builtin-templates.json';
it('ships the web catalog as data without creating records', () => {
  const content = JSON.stringify({ programs: BUILTIN_TEMPLATES, workouts: WORKOUT_TEMPLATES }, null, 2);
  if (process.env.WRITE_IOS_TEMPLATES === '1') writeFileSync(resource, content + '\n');
  expect(JSON.parse(readFileSync(resource, 'utf8'))).toEqual(JSON.parse(content));
});

// TEMPLATE_REPLAY_DIR points at the synthetic backups from testBuiltinTemplateEveryProgramAndWorkout.
// Compare by chronological slot. Only random IDs, timestamps and group tokens differ.
function structure(file: Backup) {
  const rows = file.spaces[0]!.records;
  expect(rows.programs).toHaveLength(1);
  const { id, createdAt, updatedAt, ...program } = (rows.programs as Program[])[0]!;
  expect(rows.setLogs).toEqual([]);
  expect(rows.programStates).toEqual([]);
  const days = new Map<string, number>();
  const exercises = new Map<string, string>();
  const groups = new Map<string, string>();
  const result: Record<string, unknown> = { program };
  for (const { id: key, programId, createdAt, updatedAt, ...day } of rows.days as Day[]) {
    expect(programId).toBe(id);
    days.set(key, day.order);
    result['day/' + day.order] = day;
  }
  for (const { id: key, programId, dayId, createdAt, updatedAt, supersetId, ...ex } of
    [...rows.exercises as Exercise[]].sort((a, b) => a.order - b.order)) {
    expect(programId).toBe(id);
    expect(days.has(dayId)).toBe(true);
    const slot = days.get(dayId) + '/' + ex.order;
    exercises.set(key, slot);
    if (supersetId && !groups.has(supersetId)) groups.set(supersetId, slot);
    result['exercise/' + slot] = { ...ex, group: supersetId && groups.get(supersetId) };
  }
  for (const { id: key, programId, exerciseId, createdAt, updatedAt, ...plan } of rows.setPlans as SetPlan[]) {
    expect(programId).toBe(id);
    expect(exercises.has(exerciseId)).toBe(true);
    expect(key).toBe(planIdFor(exerciseId, plan.week, plan.setNumber));
    result[['plan', exercises.get(exerciseId), plan.week, plan.setNumber].join('/')] = plan;
  }
  return result;
}

const dir = process.env.TEMPLATE_REPLAY_DIR;
for (const tpl of [...BUILTIN_TEMPLATES, ...WORKOUT_TEMPLATES]) {
  it.skipIf(!dir)('replays native ' + tpl.id, async () => {
    await db.delete();
    await db.open();
    const days = 'days' in tpl ? tpl.days : [{ name: tpl.name, exercises: tpl.exercises }];
    const lifts = liftsOf({ days });
    if ('days' in tpl) {
      const startWeights = Object.fromEntries(lifts.map(({ key }, i) => [key, i + 25]));
      await createFromTemplate(tpl, tpl.name, { unit: 'lb', draft: true, startWeights });
    } else {
      await startWorkoutTemplate(tpl, 'lb');
    }
    const web = JSON.parse(JSON.stringify(await phoneSnapshot(db)));
    const read = (suffix: string) => JSON.parse(readFileSync(join(dir!, tpl.id + suffix + '.json'), 'utf8'));
    const native = read('');
    expect(parseBackup(native, Date.now()).backup).toEqual(native);
    expect(structure(native)).toEqual(structure(web));
    expect(read('-info')).toEqual({
      duration: minutesText(days.map((d) => d.exercises)),
      minutes: days.map((d) => estimateMinutes(d.exercises ?? [])),
      keys: lifts.map((l) => l.key), days: lifts.map((l) => l.days),
    });
  });
}

// Independent database, same synthetic training inputs as the Swift history test.
it.skipIf(!dir)('matches one-off suggestions from compatible history', async () => {
  await db.delete();
  await db.open();
  async function train(name: string, weight: number, reps: number, at: number,
    { week = 1, unit = 'lb', each = false, deleted = false }: {
      week?: number; unit?: 'lb' | 'kg'; each?: boolean; deleted?: boolean;
    } = {}) {
    const id = await createProgram({ name: 'History', weeks: 4, isTemplate: false });
    const day = await addDay(id, 'A', 'strength');
    const move = lift(name, '6-10', 1);
    const ex = await addExercise(day, {
      ...move, perSide: { weight: each }, progression: { ...move.progression, unit },
    });
    await logSet(planIdFor(ex, week, 1), { weight, reps });
    await db.setLogs.where('programId').equals(id).modify({ date: at });
    if (deleted) await db.programs.update(id, { deletedAt: at + 1 });
  }
  await train('back squat', 225, 10, 10, { week: 3 });
  await train('squat', 200, 10, 20);
  await train('back squat', 222, 10, 25, { deleted: true });
  await train('back squat', 90, 10, 30, { unit: 'kg' });
  await train('bench press', 150, 8, 40);
  await train('romanian deadlift', 250, 3, 50);
  await train('romanian deadlift', 50, 12, 60, { each: true });
  const native = JSON.parse(readFileSync(join(dir!, 'history.json'), 'utf8'));
  for (const id of ['full-body', 'dumbbell-full-body']) {
    const workout = WORKOUT_TEMPLATES.find((w) => w.id === id)!;
    const recs = await startWeightRecommendations(liftsOf({ days: [workout] }));
    expect(native[id]).toEqual(Object.fromEntries([...recs].filter(([, rec]) => rec.kind !== 'none')));
  }
});

it.skipIf(!dir)('matches competing logs, UTF-16 ties, archives and winning skips', async () => {
  await db.delete();
  await db.open();
  const programId = await createProgram({ name: 'History', weeks: 4, isTemplate: false });
  const day = await addDay(programId, 'A', 'strength');
  const exerciseId = await addExercise(day, lift('bench press', '6-10', 1));
  const setPlanId = planIdFor(exerciseId, 1, 1);
  const lifts = liftsOf(BUILTIN_TEMPLATES.find((tpl) => tpl.id === 'full-body-3')!);
  const record = async (id: string, updatedAt: number, weight?: number) => {
    await db.setLogs.add({
      id, exerciseId, setPlanId, programId, createdAt: updatedAt, updatedAt,
      date: updatedAt === 10 ? 10 : 5, week: 1, done: weight !== undefined,
      ...(weight === undefined ? {} : { actualWeight: weight, actualReps: 8 }),
    });
  };
  const observe = async () => {
    const rec = (await startWeightRecommendations(lifts)).get('bench press')!;
    return rec.kind === 'none' ? null : rec;
  };
  await record('first', 10, 180);
  await record('newer', 20, 120);
  const newer = await observe();
  await record('\ufffd', 30, 110);
  await record('\ud800', 30, 200);
  const tie = await observe();
  await db.exercises.update(exerciseId, { deletedAt: 35 });
  const archived = await observe();
  await record('skip', 40);
  const skipped = await observe();
  expect(JSON.parse(readFileSync(join(dir!, 'winners.json'), 'utf8'))).toEqual([newer, tie, archived, skipped]);
});
