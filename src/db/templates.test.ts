import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { isValidTimer } from '../domain/intervals';
import { BUILT_IN, findInLibrary, groupsOf, historyKey, mainMuscles, type MuscleGroup } from '../domain/library';
import { perSideOf } from '../domain/perSide';
import { parseRepRange } from '../domain/repRange';
import { fitsEquipment, liftsOf, type TemplateEquipment } from '../domain/templateInfo';
import type { SetPlan } from '../domain/types';
import { LIMITS, isValidRecord } from '../domain/validate';
import { db } from './db';
import { loadProgram, logSet, regenerate } from './repo';
import { BUILTIN_TEMPLATES, createFromTemplate, kgIncrement, type BuiltinTemplate, type TemplateExercise } from './templates';
import { WORKOUT_TEMPLATES } from './workoutTemplates';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

const template = (id: string): BuiltinTemplate => BUILTIN_TEMPLATES.find((t) => t.id === id)!;
const load = async (...args: Parameters<typeof createFromTemplate>) => (await loadProgram(await createFromTemplate(...args)))!;

describe('built-in templates', () => {
  for (const tpl of BUILTIN_TEMPLATES) {
    it(`"${tpl.name}" fills every day and builds a valid program with goals for every week`, async () => {
      expect(tpl.days.every((d) => (d.exercises?.length ?? 0) > 0)).toBe(true);

      const full = await load(tpl, tpl.name);
      expect(full.program.weeks).toBe(tpl.weeks);
      expect([...full.days].sort((a, b) => a.order - b.order).map((d) => d.name)).toEqual(tpl.days.map((d) => d.name));
      for (const d of full.days) {
        const exercises = full.exercises.filter((e) => e.dayId === d.id);
        expect(exercises.length).toBeGreaterThan(0);
        for (const e of exercises) {
          for (let w = 1; w <= tpl.weeks; w++) expect(full.plans.filter((p) => p.exerciseId === e.id && p.week === w)).toHaveLength(e.defaultSets);
        }
      }
      // Everything it creates passes the same checks as data synced from another phone.
      for (const [kind, rows] of [['programs', [full.program]], ['days', full.days], ['exercises', full.exercises], ['setPlans', full.plans]] as const) {
        for (const r of rows) expect(isValidRecord(kind, r)).toBe(true);
      }
      // Left blank, a lift has no weight goal in any week.
      expect(full.plans.every((p) => p.goalWeight === undefined)).toBe(true);
    });
  }

  it('cover every program type, and have something for dumbbells only and for no equipment', () => {
    expect(new Set(BUILTIN_TEMPLATES.map((t) => t.programType ?? 'strength'))).toEqual(new Set(['strength', 'cardio', 'mobility']));
    const strength = BUILTIN_TEMPLATES.filter((t) => t.programType === undefined);
    expect(strength.filter((t) => fitsEquipment(t, 'no equipment')).map((t) => t.id)).toEqual(['bodyweight-3', 'first-jumps-2']);
    expect(strength.filter((t) => fitsEquipment(t, 'dumbbells')).map((t) => t.id)).toEqual(['dumbbell-full-body-3', 'bodyweight-3', 'first-jumps-2']);
    for (const t of BUILTIN_TEMPLATES) if (t.programType === 'cardio') expect(t.days.every((d) => d.type === 'cardio')).toBe(true);
  });

  it('turn pound increments into kilogram ones', async () => {
    const full = await load(template('upper-lower-4'), 'kg', { unit: 'kg' });
    const want = template('upper-lower-4').days.flatMap((d) => (d.exercises ?? []).map((x) => kgIncrement(x.progression.increment)));
    const order = new Map(full.days.map((d) => [d.id, d.order]));
    const sorted = [...full.exercises].sort((a, b) => order.get(a.dayId)! - order.get(b.dayId)! || a.order - b.order);
    expect(sorted.map((e) => e.progression.increment)).toEqual(want);
    expect(sorted.filter((e) => e.metric === 'weight_reps').every((e) => e.progression.unit === 'kg')).toBe(true);
  });

  it('link supersets, each its own, and leave the rest alone', async () => {
    const full = await load(template('full-body-2'), 'short');
    const day = full.days.find((d) => d.name === 'day 1')!;
    const ids = full.exercises
      .filter((e) => e.dayId === day.id)
      .sort((a, b) => a.order - b.order)
      .map((e) => e.supersetId);
    expect(ids.map((s) => s !== undefined)).toEqual([false, true, true, true, true, false]);
    expect(ids[1]).toBe(ids[2]);
    expect(ids[3]).toBe(ids[4]);
    expect(ids[1]).not.toBe(ids[3]);
  });
});

describe('start weights', () => {
  it('go to every day that has the lift, and the goal goes up only where every set was done', async () => {
    const tpl = template('beginner-linear-3');
    const full = await load(tpl, 'linear', { startWeights: { [historyKey('back squat', 'weight_reps')]: 100, [historyKey('bench press', 'weight_reps')]: 0 } });
    const squats = full.exercises.filter((e) => e.name === 'back squat');
    expect(squats.map((e) => e.startWeight)).toEqual([100, 100, 100]);
    // 0 is blank.
    expect(full.exercises.filter((e) => e.name !== 'back squat').every((e) => e.startWeight === undefined)).toBe(true);

    const week = (plans: SetPlan[], id: string, w: number) => plans.filter((p) => p.exerciseId === id && p.week === w).sort((a, b) => a.setNumber - b.setNumber);
    const [first, second, third] = squats;
    for (const s of [first!, third!]) for (const p of week(full.plans, s.id, 1)) await logSet(p.id, { weight: 100, reps: 5 });
    for (const [i, p] of week(full.plans, second!.id, 1).entries()) await logSet(p.id, { weight: 100, reps: i === 2 ? 4 : 5 });

    const { plans } = (await loadProgram(full.program.id))!;
    expect(squats.map((s) => week(plans, s.id, 2).map((p) => p.goalWeight))).toEqual([
      [110, 110, 110],
      [100, 100, 100],
      [110, 110, 110],
    ]);
  });

  it('move every weighted lift of every template up by its increment after a good week', async () => {
    for (const tpl of BUILTIN_TEMPLATES) {
      const lifts = liftsOf(tpl);
      if (!lifts.length) continue;
      const full = await load(tpl, tpl.name, { startWeights: Object.fromEntries(lifts.map((l) => [l.key, 100])) });
      const weighted = full.exercises.filter((e) => e.metric === 'weight_reps');
      const t = Date.now();
      // Written straight in: logging one by one regenerates the program every time.
      await db.setLogs.bulkAdd(
        full.plans
          .filter((p) => p.week === 1 && weighted.some((e) => e.id === p.exerciseId))
          .map((p) => ({ id: `log-${p.id}`, programId: p.programId, exerciseId: p.exerciseId, setPlanId: p.id, week: 1, date: t, actualWeight: p.goalWeight, actualReps: p.goalReps, done: true, createdAt: t, updatedAt: t })),
      );
      await regenerate(full.program.id);
      const { plans } = (await loadProgram(full.program.id))!;
      for (const e of weighted) {
        const goals = plans.filter((p) => p.exerciseId === e.id && p.week === 2).map((p) => p.goalWeight);
        expect(goals, `${tpl.id} ${e.name}`).toEqual(Array(e.defaultSets).fill(100 + e.progression.increment));
      }
    }
  }, 30_000);
});

// ---------- what's written in them, programs and one-off workouts alike ----------

const ALL: { id: string; name: string; summary: string; about?: string; equipment: TemplateEquipment[]; days: TemplateExercise[][] }[] = [
  ...BUILTIN_TEMPLATES.map((t) => ({ ...t, days: t.days.map((d) => d.exercises ?? []) })),
  ...WORKOUT_TEMPLATES.map((t) => ({ ...t, days: [t.exercises] })),
];

describe('template content', () => {
  it('has unique ids and names, and text that fits', () => {
    for (const list of [BUILTIN_TEMPLATES, WORKOUT_TEMPLATES]) {
      expect(new Set(list.map((t) => t.id)).size).toBe(list.length);
      expect(new Set(list.map((t) => t.name)).size).toBe(list.length);
    }
    for (const t of ALL) {
      expect(t.id).toMatch(/^[a-z0-9]+(-[a-z0-9]+)*$/);
      expect(t.name.length, t.id).toBeLessThanOrEqual(40);
      expect(t.summary.length, t.id).toBeLessThanOrEqual(160);
      expect((t.about ?? '').length, t.id).toBeLessThanOrEqual(LIMITS.notes);
    }
  });

  it('has sane sets, ranges, rests, progressions and timers, and no start weights', () => {
    for (const t of ALL) {
      for (const x of t.days.flat()) {
        const at = `${t.id}: ${x.name}`;
        expect(x.startWeight, at).toBeUndefined();
        expect(x.restSeconds, at).toBeGreaterThanOrEqual(0);
        expect(x.restSeconds, at).toBeLessThanOrEqual(600);
        if (x.metric === 'interval') expect(isValidTimer(x.timer), at).toBe(true);
        else expect(parseRepRange(x.repRange)?.kind, at).toBe(x.metric === 'time' ? 'seconds' : 'reps');
        // A throw keeps its ball: it's about speed, not weight.
        const goesUp = x.metric === 'weight_reps' && !x.name.startsWith('medicine ball');
        expect(x.progression, at).toMatchObject({ type: goesUp ? 'double_progression' : 'none', unit: 'lb' });
        expect(x.progression.increment > 0, at).toBe(goesUp);
      }
      for (const day of t.days) {
        expect(day.at(-1)!.supersetWithNext, t.id).toBeUndefined();
        expect(new Set(day.map((x) => x.name)).size, t.id).toBe(day.length);
      }
    }
  });

  it('uses catalog names, logged the same way, that can be done with the equipment it lists', () => {
    for (const t of ALL) {
      for (const x of t.days.flat()) {
        if (x.metric === 'interval' || x.name === 'cardio of your choice') continue;
        const entry = findInLibrary(x.name, BUILT_IN);
        expect(entry?.metric, `${t.id}: ${x.name}`).toBe(x.metric);
        // Jump rope is in the first template's circuit; nobody needs telling.
        if (x.name === 'jump rope') continue;
        // The library calls a box or a medicine ball "other"; a template names it.
        const needs = entry!.equipment.map((q) => (q !== 'other' ? q : x.name.startsWith('medicine ball') ? 'medicine ball' : 'plyo box'));
        expect(
          needs.some((q) => q === 'bodyweight' || t.equipment.includes(q)),
          `${t.id}: ${x.name} needs ${needs}`,
        ).toBe(true);
      }
    }
  });

  it('marks what is per side', () => {
    const marks = (id: string) =>
      ALL.find((t) => t.id === id)!
        .days.flat()
        .filter((x) => perSideOf(x).amount)
        .map((x) => x.name);
    expect(marks('mobility-3')).toEqual([
      '90/90 hold',
      'pigeon stretch',
      'kneeling hip flexor stretch',
      'standing calf stretch',
      'thread the needle',
      'thoracic bridge',
      'cross-body shoulder stretch',
      "world's greatest stretch",
      'downward dog to low lunge',
      'lizard stretch',
      'wall hamstring stretch',
    ]);
    expect(marks('bodyweight-3')).toEqual(['split squat', 'single leg glute bridge', 'bodyweight reverse lunge', 'side plank', 'cossack squat', 'single leg glute bridge']);
    expect(marks('one-kettlebell')).toEqual(['one arm kettlebell shoulder press', 'one arm kettlebell row', 'suitcase carry']);
    expect(marks('jump-up-and-out-2')).toEqual(['split squat jump', 'single-leg hop and stick']);
    expect(marks('side-to-side')).toEqual(['single-leg hop and stick', 'single-leg lateral line hop']);
    // The name doesn't give these away.
    expect(marks('throw-and-push')).toEqual(['medicine ball shot put', 'medicine ball cross slam']);
    const rdl = template('dumbbell-full-body-3').days[0]!.exercises!.find((x) => x.name === 'romanian deadlift')!;
    expect(perSideOf(rdl)).toEqual({ weight: true });
  });

  it('never supersets two lifts for the same main muscle', () => {
    const mains = (x: TemplateExercise) => mainMuscles(findInLibrary(x.name, BUILT_IN)!).flatMap(groupsOf);
    for (const t of ALL) {
      for (const day of t.days) {
        day.forEach((x, i) => {
          if (!x.supersetWithNext) return;
          const next = day[i + 1]!;
          expect(
            mains(x).filter((m) => mains(next).includes(m)),
            `${t.id}: ${x.name} + ${next.name}`,
          ).toEqual([]);
        });
      }
    }
  });
});

/** Sets a week per muscle, counted as the body map does: in full for main muscles, half for the others. */
function weeklySets(tpl: BuiltinTemplate): (m: MuscleGroup) => number {
  const sets = new Map<MuscleGroup, number>();
  for (const x of tpl.days.flatMap((d) => d.exercises ?? [])) {
    const entry = findInLibrary(x.name, BUILT_IN);
    if (!entry) continue;
    const main = mainMuscles(entry);
    for (const muscle of entry.muscles) for (const g of groupsOf(muscle)) sets.set(g, (sets.get(g) ?? 0) + x.defaultSets * (main.includes(muscle) ? 1 : 0.5));
  }
  return (m) => sets.get(m) ?? 0;
}

describe('weekly volume', () => {
  const BIG: MuscleGroup[] = ['chest', 'lats', 'upper back', 'quads', 'glutes', 'hamstrings'];
  // At least 4 sets a week keeps a muscle growing (Iversen 2021); around 10 is the usual target for size (ACSM 2026).
  const floor: Record<string, number> = { 'full-body-3': 6, 'full-body-2': 4, 'upper-lower-4': 9, 'push-pull-legs-6': 10, 'dumbbell-full-body-3': 6 };
  for (const [id, min] of Object.entries(floor)) {
    it(`"${id}" gives every big muscle at least ${min} sets, and none a pile`, () => {
      const sets = weeklySets(template(id));
      for (const m of BIG) {
        expect(sets(m), m).toBeGreaterThanOrEqual(min);
        expect(sets(m), m).toBeLessThanOrEqual(24);
      }
    });
  }
});
