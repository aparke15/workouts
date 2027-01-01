import { db } from '../../../src/db/db';
import type { ExerciseInput } from '../../../src/db/repo';
import { planIdFor } from '../../../src/domain/ids';
import type { Actuals, Exercise, ID, Progression } from '../../../src/domain/types';
import type { CaseDef, Harness } from '../harness';
import { BENCH, PARITY_TEMPLATE, PLANK, ROW, SQUAT, dayNamed, exerciseNamed } from '../views';

/** Logs a set through repo.logSet. */
export const log = (h: Harness, planId: ID, actual: Actuals, done = true) => h.do('repo.logSet', { planId, actual, done });

/** The input an exercise was made from, with `patch` (what the exercise editor sends to updateExercise). */
async function inputOf(id: ID, patch: Partial<ExerciseInput>): Promise<ExerciseInput> {
  const e = (await db.exercises.get(id)) as Exercise;
  return { name: e.name, metric: e.metric, repRange: e.repRange, defaultSets: e.defaultSets, startWeight: e.startWeight, progression: e.progression, restSeconds: e.restSeconds, timer: e.timer, perSide: e.perSide, bar: e.bar, notes: e.notes, lastSet: e.lastSet, ...patch };
}

/** Builds the parity template program and makes it active (setup). */
export async function parityProgram(h: Harness, name = 'parity'): Promise<{ pid: ID; upper: ID; lower: ID }> {
  const pid = await h.do<ID>('templates.createFromTemplate', { template: PARITY_TEMPLATE, name });
  await h.do('repo.setActiveProgram', { id: pid });
  return { pid, upper: await dayNamed(pid, 'upper a'), lower: await dayNamed(pid, 'lower a') };
}

const view = (h: Harness, programId: ID, dayId: ID, week: number) => h.do('views.dayView', { programId, dayId, week });

const w1: CaseDef = {
  name: 'w1-superset-round-undo-retry',
  title: 'W1: two-day program with a superset and a manual goal; log a round, undo the last set and record it again; a failed write changes nothing and the retry lands',
  journeys: ['W1', 'log-workout', 'superset', 'new-program'],
  zone: 'America/Chicago',
  start: '2026-06-01T07:00',
  notes: [
    'The injected failure (fixture.failAfter) logs the set and then throws inside the same transaction (repo.tx), so IndexedDB rolls it back: the set stays open and nothing advances.',
    'views.afterSet is asked before each set is saved, from the day as it was (src/domain/afterSet.ts).',
  ],
  async run(h) {
    const pid = await h.do<ID>('repo.createProgram', { input: { name: 'w1 program', weeks: 2, isTemplate: false } });
    const push = await h.do<ID>('repo.addDay', { programId: pid, name: 'push', type: 'strength' });
    const pull = await h.do<ID>('repo.addDay', { programId: pid, name: 'pull', type: 'strength' });
    const fly: ExerciseInput = { name: 'cable fly', metric: 'weight_reps', repRange: '12-15', defaultSets: 2, startWeight: 11.25, progression: { type: 'double_progression', increment: 1.25, unit: 'kg' }, restSeconds: 60 };
    const a = await h.do<ID>('repo.addExercise', { dayId: push, input: { ...BENCH, defaultSets: 2 } });
    const b = await h.do<ID>('repo.addExercise', { dayId: push, input: fly });
    await h.do('repo.addExercise', { dayId: pull, input: ROW });
    await h.do('repo.setSupersetWithNext', { exerciseId: a, link: true });
    await h.do('repo.setActiveProgram', { id: pid });
    const a1 = planIdFor(a, 1, 1);
    const a2 = planIdFor(a, 1, 2);
    const b1 = planIdFor(b, 1, 1);
    const b2 = planIdFor(b, 1, 2);
    await h.do('repo.setGoalOverride', { planId: a1, values: { weight: 25, reps: 10 }, scope: 'week' });
    await h.do('repo.setGoalOverride', { planId: b1, values: { reps: 14 }, scope: 'future' });
    await view(h, pid, push, 1);
    await h.do('workout.startWorkout', { programId: pid, dayId: push, week: 1 });

    await h.do('views.afterSet', { programId: pid, dayId: push, week: 1, planId: a1 });
    await log(h, a1, { weight: 25, reps: 10 });
    await h.do('views.afterSet', { programId: pid, dayId: push, week: 1, planId: b1 });
    await h.do('undo.undoable', { op: 'repo.logSet', args: { planId: b1, actual: { weight: 11.25, reps: 14 } } });
    const undoable = h.step;
    await h.checkpoint('round 1 logged');
    await h.do('undo.undo', { undoable });
    await view(h, pid, push, 1);
    await log(h, b1, { weight: 11.25, reps: 15 });

    await h.do('fixture.failAfter', { op: 'repo.logSet', args: { planId: a2, actual: { weight: 22.5, reps: 12 } }, message: 'injected write failure' }, { expectError: true });
    await view(h, pid, push, 1);
    await h.do('views.afterSet', { programId: pid, dayId: push, week: 1, planId: a2 });
    await log(h, a2, { weight: 22.5, reps: 12 });
    await h.do('views.afterSet', { programId: pid, dayId: push, week: 1, planId: b2 });
    await log(h, b2, { weight: 11.25, reps: 15 });
    await h.do('workout.finishWorkout');
    await view(h, pid, push, 2);
    await h.do('views.programView', { programId: pid });
  },
};

const regenerate: CaseDef = {
  name: 'program-regeneration',
  title: 'ADR 0002: every write that moves goals regenerates set plans; slot ids are reused unless a slot still holds a log',
  journeys: ['edit-workout', 'new-program', 'local/new-week', 'W1'],
  zone: 'Europe/Berlin',
  start: '2026-02-02T18:00',
  notes: [
    'Set plan ids are slots (src/domain/ids.ts planIdFor): exerciseId:wN:sM. A removed set whose plan still has a log stays archived, and the set made again in that slot draws a fresh id (src/db/repo.ts regenerate).',
  ],
  async setup(h) {
    await parityProgram(h, 'regen');
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, BENCH.name);
    const row = await exerciseNamed(upper, ROW.name);
    const squat = await exerciseNamed(lower, SQUAT.name);
    const plank = await exerciseNamed(lower, PLANK.name);
    await h.do('views.programView', { programId: pid });

    for (const s of [1, 2, 3]) await log(h, planIdFor(squat, 1, s), { weight: 82.5, reps: s === 3 ? 8 : 5, ...(s === 3 ? { type: 'amrap' as const } : {}) });
    await view(h, pid, lower, 2);

    await h.do('repo.changeSetCount', { exerciseId: bench, week: 1, delta: 1, scope: 'week' });
    await h.do('repo.changeSetCount', { exerciseId: bench, week: 2, delta: 1, scope: 'future' });
    const s4 = planIdFor(bench, 1, 4);
    await log(h, s4, { weight: 20, reps: 12 });
    await h.do('repo.removeSet', { planId: s4, scope: 'week' });
    await h.do('repo.changeSetCount', { exerciseId: bench, week: 1, delta: 1, scope: 'week' });
    await view(h, pid, upper, 1);

    const row2 = planIdFor(row, 2, 1);
    await h.do('repo.setGoalOverride', { planId: row2, values: { weight: 45 }, scope: 'future' });
    await view(h, pid, upper, 3);
    await h.do('repo.clearGoalOverride', { planId: row2 });
    await h.do('repo.updateExercise', { id: row, input: await inputOf(row, { defaultSets: 4 }) }, { note: 'the exercise editor sends the whole input back with one field changed' });

    await h.do('repo.addWeek', { programId: pid });
    await h.do('repo.removeLastWeek', { programId: pid });
    await h.do('repo.addCycles', { programId: pid, cycles: 1 });
    await h.do('repo.addCycles', { programId: pid, cycles: 40 }, { expectError: true });

    await h.do('repo.archiveExercise', { id: plank });
    await h.do('views.programView', { programId: pid });
    await h.do('repo.restoreExercise', { id: plank });
    await h.do('repo.addExercise', { dayId: lower, input: { ...PLANK, name: 'side plank' }, weeks: { from: 2, until: 3 } });
    await view(h, pid, lower, 2);
    await h.do('views.programView', { programId: pid });
  },
};

const states: CaseDef = {
  name: 'program-states',
  title: 'Program states: active per type, up next, ended, reopened, inactive, type change, drafts',
  journeys: ['several-programs', 'new-program', 'delete-program'],
  zone: 'America/Los_Angeles',
  start: '2026-04-10T12:00',
  async setup(h) {
    await h.do('templates.createFromTemplate', { template: PARITY_TEMPLATE, name: 'block a' });
    await h.do('templates.createFromTemplate', { template: PARITY_TEMPLATE, name: 'block b' });
    await h.do('repo.createProgram', { input: { name: 'zone 2', weeks: 2, isTemplate: false, type: 'cardio' } });
  },
  async run(h) {
    const byName = async (n: string) => (await db.programs.toArray()).find((p) => p.name === n)!.id;
    const a = await byName('block a');
    const b = await byName('block b');
    const c = await byName('zone 2');
    await h.do('repo.listPrograms');
    await h.do('repo.setActiveProgram', { id: a });
    await h.do('repo.queueNext', { id: b });
    await h.do('repo.setActiveProgram', { id: c });
    await h.do('repo.listPrograms');
    await h.do('repo.endProgram', { id: a });
    await h.do('repo.getActivePrograms');
    await h.do('repo.reopenProgram', { id: a });
    await h.do('repo.listPrograms');
    await h.do('repo.setInactive', { id: b });
    await h.do('repo.setProgramType', { id: b, type: 'mobility' });
    const d = await h.do<ID>('repo.createProgram', { input: { name: 'draft block', weeks: 4, isTemplate: false, draft: true } });
    await h.do('repo.listDrafts');
    await h.do('repo.finishDraft', { id: d, makeActive: true });
    await h.do('repo.finishDraft', { id: d, makeActive: true }, { expectError: true });
    await h.do('repo.listPrograms');
  },
};

const lb: Progression = { type: 'double_progression', increment: 5, unit: 'lb' };
const PRESS: ExerciseInput = { name: 'machine press', metric: 'weight_reps', repRange: '8-12', defaultSets: 1, startWeight: 100, progression: lb, restSeconds: 90 };
const CHANGED = 'block 2, other units and sides';
const POUNDS = 'block 1 in pounds';

const recommendations: CaseDef = {
  name: 'recommendations-next-goals',
  title: 'Next goals after logging (double progression, fixed increment, amrap last set), records from earlier days, and start-weight recommendations for the next program',
  journeys: ['W1', 'history', 'new-program', 'log-workout'],
  zone: 'Australia/Sydney',
  start: '2026-08-03T06:30',
  notes: [
    'Fractional kilogram weights and increments throughout (22.5 + 2.5, 41.25 + 1.25).',
    'The next program can use another unit (the history is converted, `converted`) or count weight or reps per side where the finished one does not (those sets are left out, `excluded`).',
  ],
  async setup(h) {
    await parityProgram(h, 'block 1');
    // The next block as a template: the lifts of block 1 in pounds, or counted another way.
    const shape = async (name: string, lifts: ExerciseInput[], isTemplate: boolean) => {
      const id = await h.do<ID>('repo.createProgram', { input: { name, weeks: 2, isTemplate } });
      const day = await h.do<ID>('repo.addDay', { programId: id, name: 'upper a', type: 'strength' });
      for (const input of lifts) await h.do('repo.addExercise', { dayId: day, input });
    };
    await shape(CHANGED, [
      { ...BENCH, startWeight: 45, progression: lb },
      { ...BENCH, perSide: {} },
      { ...ROW, startWeight: undefined, progression: lb },
      { ...ROW, perSide: { amount: true } },
      { ...ROW, startWeight: undefined, perSide: { weight: true, amount: true } },
      { ...PRESS, startWeight: undefined, progression: BENCH.progression },
    ], true);
    await shape(POUNDS, [PRESS], false);
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const bench = await exerciseNamed(upper, BENCH.name);
    const row = await exerciseNamed(upper, ROW.name);
    // Week 1: bench at the top of the range on every set (bump), row in range (fixed increment anyway).
    for (const s of [1, 2, 3]) await log(h, planIdFor(bench, 1, s), { weight: 22.5, reps: 12 });
    for (const s of [1, 2, 3]) await log(h, planIdFor(row, 1, s), { weight: 41.25, reps: s === 3 ? 9 : 12 });
    await view(h, pid, upper, 2);
    // Two days later: a heavier set is a record; the first set back is compared with earlier days only.
    h.at('2026-08-05T06:30');
    await h.do('stats.logSetWithOutcome', { planId: planIdFor(bench, 2, 1), actual: { weight: 25, reps: 10 } });
    await h.do('stats.logSetWithOutcome', { planId: planIdFor(bench, 2, 2), actual: { weight: 25, reps: 7 } });
    await h.do('stats.logSetWithOutcome', { planId: planIdFor(bench, 2, 3), actual: { weight: 25, reps: 6 } });
    for (const s of [1, 2, 3]) await log(h, planIdFor(row, 2, s), { weight: 42.5, reps: 15 });
    await view(h, pid, upper, 3);
    await h.do('repo.endProgram', { id: pid });
    const recs = await h.do<{ exercise: Exercise; rec: { weight?: number } }[]>('repo.recommendationsFor', { sourceId: pid, finishedId: pid });
    // As src/ui/screens/NextProgram.tsx sends them: the recommendation, else the source's start weight, else no weight (null here, undefined there).
    const startWeights = Object.fromEntries(recs.map((r) => [r.exercise.id, r.rec.weight ?? r.exercise.startWeight ?? null]));
    const next = await h.do<ID>('repo.copyProgram', { sourceId: pid, opts: { name: 'block 2', isTemplate: false, startWeights } }, { note: 'startWeights as NextProgram.tsx sends them: rec.weight ?? exercise.startWeight, by exercise id; null is undefined (no weight)' });
    await view(h, next, await dayNamed(next, 'upper a'), 1);
    await h.do('views.logsOf', { programId: pid });
    // null clears a weight the source had; a missing key keeps it (programCopy.ts).
    const cleared = await h.do<ID>('repo.copyProgram', { sourceId: pid, opts: { name: 'block 2 cleared', isTemplate: false, startWeights: { [bench]: null } } }, { note: 'null in startWeights clears the source weight (undefined in the web); exercises not in the map keep theirs' });
    await view(h, cleared, await dayNamed(cleared, 'upper a'), 1);
    // Another unit, and another way of counting: kilograms to pounds...
    const named = async (name: string) => (await db.programs.toArray()).find((p) => p.name === name)!.id;
    const [changed, pounds] = [await named(CHANGED), await named(POUNDS)];
    await h.do('repo.recommendationsFor', { sourceId: changed, finishedId: pid });
    // ...and pounds to kilograms.
    const press = await exerciseNamed(await dayNamed(pounds, 'upper a'), PRESS.name);
    await log(h, planIdFor(press, 1, 1), { weight: 100, reps: 12 });
    await h.do('repo.recommendationsFor', { sourceId: changed, finishedId: pounds });
    await h.do('repo.recommendationsFor', { sourceId: pounds, finishedId: pounds });
  },
};

export const PROGRAM_CASES: CaseDef[] = [w1, regenerate, states, recommendations];
