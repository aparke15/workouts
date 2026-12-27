import { latestPerPlan, listPrograms, mustLoad } from '../../src/db/repo';
import type { BuiltinTemplate } from '../../src/db/templates';
import type { ExerciseInput } from '../../src/db/repo';
import { afterSet } from '../../src/domain/afterSet';
import { effectiveGoal, isOverridden, setStatus } from '../../src/domain/goals';
import { perSideOf } from '../../src/domain/perSide';
import { programType } from '../../src/domain/programState';
import { plansFor, sortedExercisesFor } from '../../src/domain/progress';
import { plannedType } from '../../src/domain/setTypes';
import { supersetLabels } from '../../src/domain/superset';
import type { ID, Progression } from '../../src/domain/types';
import { db } from '../../src/db/db';

/*
 * What the screens read, as plain data for the fixtures: each is built only from the web's own
 * functions (src/db/repo.ts loadProgram and src/domain), so a native client compares the same
 * outcome, not a copy of the rule.
 */

const kg = (type: Progression['type'], increment: number): Progression => ({ type, increment, unit: 'kg' });
const none: Progression = { type: 'none', increment: 0, unit: 'kg' };

/** Synthetic two-day program in kilograms with fractional weights and increments. */
export const BENCH: ExerciseInput = { name: 'dumbbell bench press', metric: 'weight_reps', repRange: '8-12', defaultSets: 3, startWeight: 22.5, progression: kg('double_progression', 2.5), restSeconds: 90 };
export const ROW: ExerciseInput = { name: 'cable row', metric: 'weight_reps', repRange: '10-15', defaultSets: 3, startWeight: 41.25, progression: kg('fixed_increment', 1.25), restSeconds: 90 };
export const SQUAT: ExerciseInput = { name: 'barbell back squat', metric: 'weight_reps', repRange: '5', defaultSets: 3, startWeight: 82.5, progression: kg('fixed_increment', 2.5), restSeconds: 180, lastSet: 'amrap' };
export const LUNGE: ExerciseInput = { name: 'walking lunge', metric: 'weight_reps', repRange: '10-12', defaultSets: 2, startWeight: 12.5, progression: kg('double_progression', 1.25), restSeconds: 60 };
export const PLANK: ExerciseInput = { name: 'plank', metric: 'time', repRange: '30s-45s', defaultSets: 2, progression: none, restSeconds: 45 };

export const PARITY_TEMPLATE: BuiltinTemplate = {
  id: 'parity',
  name: 'parity program',
  summary: 'synthetic, for fixtures/parity',
  level: 'beginner',
  equipment: ['barbell', 'dumbbell', 'cable', 'bench'],
  weeks: 3,
  days: [
    { name: 'upper a', type: 'strength', exercises: [BENCH, ROW] },
    { name: 'lower a', type: 'strength', exercises: [SQUAT, LUNGE, PLANK], notes: 'brace before each rep' },
  ],
};

/** A day's exercises for a week as the workout screen lists them: order, supersets, per-side, and each set's goal, planned type and log. */
export async function dayView(programId: ID, dayId: ID, week: number) {
  const full = await mustLoad(programId);
  const exercises = sortedExercisesFor(full, dayId, week);
  const plans = plansFor(full, dayId, week);
  const logs = new Map(full.logs.map((l) => [l.setPlanId, l]));
  const labels = supersetLabels(exercises);
  return {
    currentWeek: full.currentWeek,
    exercises: exercises.map((ex) => {
      const mine = plans.filter((p) => p.exerciseId === ex.id).sort((a, b) => a.setNumber - b.setNumber);
      return {
        id: ex.id,
        name: ex.name,
        superset: labels.get(ex.id),
        swapOf: ex.swapOf,
        perSide: perSideOf(ex),
        restSeconds: ex.restSeconds,
        sets: mine.map((p) => {
          const log = logs.get(p.id);
          const goal = effectiveGoal(p);
          return {
            planId: p.id,
            setNumber: p.setNumber,
            goal,
            overridden: isOverridden(p),
            plannedType: plannedType(ex, p, mine),
            status: setStatus(ex.metric, goal, log),
            log: log && { id: log.id, done: log.done, weight: log.actualWeight, reps: log.actualReps, time: log.actualTime, type: log.type },
          };
        }),
      };
    }),
  };
}

/** The plan id of set `setNumber` of `exerciseId` in `week`, as loaded now. */
export async function planOf(programId: ID, exerciseId: ID, week: number, setNumber: number): Promise<ID> {
  const full = await mustLoad(programId);
  const p = full.plans.find((x) => x.exerciseId === exerciseId && x.week === week && x.setNumber === setNumber);
  if (!p) throw new Error(`no set ${setNumber} of ${exerciseId} in week ${week}`);
  return p.id;
}

/** What happens after logging `planId` (src/domain/afterSet.ts), from the day as it is before the set is saved. */
export async function afterSetView(programId: ID, dayId: ID, week: number, planId: ID, done = true) {
  const full = await mustLoad(programId);
  const plan = full.plans.find((p) => p.id === planId);
  if (!plan) throw new Error(`no plan ${planId}`);
  const logged = new Set(full.logs.map((l) => l.setPlanId));
  return afterSet({ day: sortedExercisesFor(full, dayId, week), plans: plansFor(full, dayId, week), logged, exerciseId: plan.exerciseId, planId, edit: logged.has(planId), done });
}

/** A program's shape: weeks, current week, days in order and the exercises on each (archived ones apart). */
export async function programView(programId: ID) {
  const full = await mustLoad(programId);
  return {
    name: full.program.name,
    weeks: full.program.weeks,
    cycleWeeks: full.program.cycleWeeks,
    currentWeek: full.currentWeek,
    endedAt: full.program.endedAt,
    days: [...full.days]
      .sort((a, b) => a.order - b.order)
      .map((d) => ({
        id: d.id,
        name: d.name,
        exercises: full.exercises
          .filter((e) => e.dayId === d.id)
          .sort((a, b) => a.order - b.order)
          .map((e) => ({ id: e.id, name: e.name, activeFromWeek: e.activeFromWeek, activeUntilWeek: e.activeUntilWeek, weekSetCounts: e.weekSetCounts })),
      })),
    archived: full.archived.map((e) => e.id).sort(),
    plans: full.plans.length,
    logs: full.logs.length,
  };
}

/** The program list: each program with its state. */
export const programsView = async () =>
  (await listPrograms()).map((e) => ({ id: e.program.id, name: e.program.name, type: programType(e.program), status: e.status }));

/** A day's id by name in a program. */
export async function dayNamed(programId: ID, name: string): Promise<ID> {
  const d = (await db.days.where('programId').equals(programId).toArray()).find((x) => x.name === name && x.deletedAt === undefined);
  if (!d) throw new Error(`no day ${name}`);
  return d.id;
}

/** An exercise's id by name on a day (live, not swapped out). */
export async function exerciseNamed(dayId: ID, name: string): Promise<ID> {
  const e = (await db.exercises.where('dayId').equals(dayId).toArray()).find((x) => x.name === name && x.deletedAt === undefined && x.replacedById === undefined);
  if (!e) throw new Error(`no exercise ${name}`);
  return e.id;
}

/** Live logs of a program, one per plan, as history reads them. */
export async function logsOf(programId: ID) {
  const logs = latestPerPlan((await db.setLogs.where('programId').equals(programId).toArray()).filter((l) => l.deletedAt === undefined));
  return logs.map((l) => ({ id: l.id, setPlanId: l.setPlanId, week: l.week, done: l.done, weight: l.actualWeight, reps: l.actualReps, time: l.actualTime, type: l.type })).sort((a, b) => (a.setPlanId < b.setPlanId ? -1 : 1));
}
