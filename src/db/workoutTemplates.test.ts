import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { ONE_OFFS_ID } from '../domain/oneOff';
import type { PerSide } from '../domain/perSide';
import { groupSupersets } from '../domain/superset';
import type { TemplateLift } from '../domain/templateInfo';
import type { ProgramType } from '../domain/types';
import { isValidRecord } from '../domain/validate';
import { db } from './db';
import { startOneOff, startWorkoutTemplate } from './oneOff';
import { addDay, addExercise, createProgram, loadProgram, logSet } from './repo';
import { startWeightRecommendations } from './startWeights';
import { lift } from './templates';
import { currentSession, finishWorkout, startWorkout } from './workout';
import { WORKOUT_TEMPLATES } from './workoutTemplates';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

const template = (id: string) => WORKOUT_TEMPLATES.find((t) => t.id === id)!;
const oneOffDay = async (dayId: string) => {
  const full = (await loadProgram(ONE_OFFS_ID))!;
  return { full, day: full.days.find((d) => d.id === dayId)!, exercises: full.exercises.filter((e) => e.dayId === dayId).sort((a, b) => a.order - b.order) };
};

/** A program with one lift, its sets logged in week 1 as `[weight, reps]`. */
async function train(name: string, sets: [number, number][], opts: { repRange?: string; week?: number; perSide?: PerSide } = {}) {
  const programId = await createProgram({ name: 'block', weeks: 4, isTemplate: false });
  const exerciseId = await addExercise(await addDay(programId, 'a', 'strength'), { ...lift(name, opts.repRange ?? '6-10', sets.length), perSide: opts.perSide });
  const plans = (await loadProgram(programId))!.plans.filter((p) => p.exerciseId === exerciseId && p.week === (opts.week ?? 1)).sort((a, b) => a.setNumber - b.setNumber);
  for (const [i, [weight, reps]] of sets.entries()) await logSet(plans[i]!.id, { weight, reps });
}

/** Logs happen in order: the next one is later than everything so far. */
const later = async () => {
  await db.setLogs.toCollection().modify((l) => {
    l.date -= 86400_000;
  });
};

describe('workout templates', () => {
  it('cover every type', () => {
    expect(new Set(WORKOUT_TEMPLATES.map((t): ProgramType => t.programType ?? 'strength'))).toEqual(new Set(['strength', 'cardio', 'mobility']));
  });

  for (const tpl of WORKOUT_TEMPLATES) {
    it(`"${tpl.name}" starts as a one-off with everything in it`, async () => {
      const dayId = await startWorkoutTemplate(tpl, 'lb', 1_000);
      expect(await currentSession()).toMatchObject({ programId: ONE_OFFS_ID, dayId, week: 1, startedAt: 1_000 });
      const { full, day, exercises } = await oneOffDay(dayId);
      expect(day).toMatchObject({ name: tpl.name, type: tpl.programType === 'cardio' ? 'cardio' : 'strength' });
      expect(day.notes).toBe(tpl.about);
      expect(exercises.map((e) => e.name)).toEqual(tpl.exercises.map((x) => x.name));
      for (const e of exercises) expect(full.plans.filter((p) => p.exerciseId === e.id)).toHaveLength(e.defaultSets);
      for (const [kind, rows] of [['programs', [full.program]], ['days', full.days], ['exercises', full.exercises], ['setPlans', full.plans]] as const) {
        for (const r of rows) {
          expect(isValidRecord(kind, r)).toBe(true);
          expect(r).not.toHaveProperty('supersetWithNext');
        }
      }
    });
  }

  it('keep back-to-back supersets apart', async () => {
    const { exercises } = await oneOffDay(await startWorkoutTemplate(template('hotel-room'), 'lb'));
    expect(groupSupersets(exercises).map((g) => g.map((e) => e.name))).toEqual([
      ['push-up', 'split squat'],
      ['single leg glute bridge', 'plank'],
      ['superman', 'mountain climbers'],
    ]);
  });

  it('aim at a weight from history when it was lifted in this rep range, and only then', async () => {
    await train('back squat', [[200, 10], [200, 10], [200, 10]]);
    await train('bench press', [[150, 8], [150, 7]]);
    // Heavy triples say nothing sure about sets of 8-10.
    await train('romanian deadlift', [[250, 3], [250, 3]], { repRange: '3' });
    const { exercises } = await oneOffDay(await startWorkoutTemplate(template('full-body'), 'lb'));
    expect(Object.fromEntries(exercises.filter((e) => e.startWeight !== undefined).map((e) => [e.name, e.startWeight]))).toEqual({ 'back squat': 210, 'bench press': 150 });
  });

  it('never turn a barbell weight into one for each hand', async () => {
    await train('romanian deadlift', [[185, 12], [185, 12], [185, 12]], { repRange: '8-12' });
    const { exercises } = await oneOffDay(await startWorkoutTemplate(template('dumbbell-full-body'), 'lb'));
    expect(exercises.find((e) => e.name === 'romanian deadlift')).toMatchObject({ perSide: { weight: true } });
    expect(exercises.every((e) => e.startWeight === undefined)).toBe(true);
  });

  it('are refused while a workout is in progress, and started twice at once make one', async () => {
    await startWorkout('p', 'd', 2, 500);
    await expect(startWorkoutTemplate(template('core'), 'lb')).rejects.toThrow('already in progress');
    expect(await currentSession()).toMatchObject({ programId: 'p', startedAt: 500 });
    expect(await db.days.count()).toBe(0);
    await db.settings.clear();
    const both = await Promise.allSettled([startWorkoutTemplate(template('core'), 'lb'), startWorkoutTemplate(template('core'), 'lb')]);
    expect(both.map((r) => r.status).sort()).toEqual(['fulfilled', 'rejected']);
    expect(await db.days.count()).toBe(1);
  });

  it('can be repeated like any one-off, notes and kind of day included', async () => {
    const first = await startWorkoutTemplate(template('intervals-10x1'), 'kg');
    const { full } = await oneOffDay(first);
    await logSet(full.plans[0]!.id, { time: 1500 });
    await finishWorkout();
    const { day, exercises } = await oneOffDay(await startOneOff({ name: 'again', from: first }));
    expect(day).toMatchObject({ name: 'again', type: 'cardio', notes: template('intervals-10x1').about });
    expect(exercises.map((e) => e.timer)).toEqual([template('intervals-10x1').exercises[0]!.timer]);
  });
});

describe('start weights from history', () => {
  const rec = async (key: string, unit: 'lb' | 'kg' = 'lb', repRange = '6-10', perSide: PerSide = {}) => {
    const l: Pick<TemplateLift, 'key' | 'repRange' | 'progression' | 'perSide'> = { key, repRange, perSide, progression: { type: 'double_progression', increment: 5, unit } };
    return (await startWeightRecommendations([l])).get(key)!;
  };

  it('go by the last program, under any name the lift goes by', async () => {
    await train('back squat', [[225, 10]], { week: 3 });
    await later();
    await train('squat', [[185, 10], [185, 10]]);
    // The older program's week 3 is not the latest, though its number is higher.
    expect(await rec('back squat')).toMatchObject({ kind: 'bump', weight: 190, reason: 'hit 10 on every set at 185, so add 5' });
    expect(await rec('bench press')).toMatchObject({ kind: 'none' });
  });

  it('go by the last one-off, not all of them', async () => {
    for (const [weight, t] of [[50, 1_000], [70, 2_000]] as const) {
      const { full, exercises } = await oneOffDay(await startWorkoutTemplate(template('dumbbell-full-body'), 'lb', t));
      const squat = exercises.find((e) => e.name === 'goblet squat')!;
      await later();
      for (const p of full.plans.filter((x) => x.exerciseId === squat.id)) await logSet(p.id, { weight, reps: 9 });
      await finishWorkout(t + 500);
    }
    expect(await rec('goblet squat')).toMatchObject({ kind: 'repeat', weight: 70 });
  });

  it('keep a total and a weight in each hand apart, both ways', async () => {
    await train('romanian deadlift', [[185, 10]]);
    expect(await rec('romanian deadlift', 'lb', '6-10', { weight: true })).toMatchObject({ kind: 'none' });
    await later();
    await train('romanian deadlift', [[50, 10]], { perSide: { weight: true } });
    expect(await rec('romanian deadlift', 'lb', '6-10', { weight: true })).toMatchObject({ kind: 'bump', weight: 55 });
    // The barbell one still goes by the barbell, though the dumbbells were later.
    expect(await rec('romanian deadlift')).toMatchObject({ kind: 'bump', weight: 190 });
  });

  it("leave out history in the other unit, and deleted programs' training", async () => {
    await train('back squat', [[200, 8]]);
    expect(await rec('back squat', 'kg')).toMatchObject({ kind: 'none' });
    await db.programs.toCollection().modify({ deletedAt: 1 });
    expect(await rec('back squat')).toMatchObject({ kind: 'none' });
  });
});
