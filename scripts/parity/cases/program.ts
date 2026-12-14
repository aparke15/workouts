import { db } from '../../../src/db/db';
import {
  addCycles,
  addDay,
  addExercise,
  addWeek,
  archiveExercise,
  changeSetCount,
  clearGoalOverride,
  copyProgram,
  createProgram,
  endProgram,
  finishDraft,
  getActivePrograms,
  listDrafts,
  logSet,
  queueNext,
  recommendationsFor,
  removeLastWeek,
  removeSet,
  reopenProgram,
  restoreExercise,
  setActiveProgram,
  setGoalOverride,
  setInactive,
  setProgramType,
  setSupersetWithNext,
  tx,
  updateExercise,
  type ExerciseInput,
} from '../../../src/db/repo';
import { logSetWithOutcome } from '../../../src/db/stats';
import { createFromTemplate } from '../../../src/db/templates';
import { undoable } from '../../../src/db/undo';
import { finishWorkout, startWorkout } from '../../../src/db/workout';
import { planIdFor } from '../../../src/domain/ids';
import type { Actuals, Exercise, ID } from '../../../src/domain/types';
import type { CaseDef, Harness } from '../harness';
import { BENCH, PARITY_TEMPLATE, PLANK, ROW, SQUAT, afterSetView, dayNamed, dayView, exerciseNamed, logsOf, programView, programsView } from '../views';

/** Logs a set through repo.logSet. */
export const log = (h: Harness, planId: ID, actual: Actuals, done = true) => h.command('repo.logSet', { planId, actual, done }, () => logSet(planId, actual, done));

/** The input an exercise was made from, with `patch` (what the exercise editor sends to updateExercise). */
async function inputOf(id: ID, patch: Partial<ExerciseInput>): Promise<ExerciseInput> {
  const e = (await db.exercises.get(id)) as Exercise;
  return { name: e.name, metric: e.metric, repRange: e.repRange, defaultSets: e.defaultSets, startWeight: e.startWeight, progression: e.progression, restSeconds: e.restSeconds, timer: e.timer, perSide: e.perSide, bar: e.bar, notes: e.notes, lastSet: e.lastSet, ...patch };
}

/** Builds the parity template program and makes it active (setup). */
export async function parityProgram(h: Harness, name = 'parity'): Promise<{ pid: ID; upper: ID; lower: ID }> {
  const pid = await h.command('templates.createFromTemplate', { template: PARITY_TEMPLATE, name }, () => createFromTemplate(PARITY_TEMPLATE, name));
  await h.command('repo.setActiveProgram', { id: pid }, () => setActiveProgram(pid));
  return { pid, upper: await dayNamed(pid, 'upper a'), lower: await dayNamed(pid, 'lower a') };
}

const w1: CaseDef = {
  name: 'w1-superset-round-undo-retry',
  title: 'W1: two-day program with a superset and a manual goal; log a round, undo the last set and record it again; a failed write changes nothing and the retry lands',
  journeys: ['W1', 'log-workout', 'superset', 'new-program'],
  zone: 'America/Chicago',
  start: '2026-06-01T07:00',
  notes: [
    'The injected failure is a write that throws inside its own transaction after logging (repo.tx), so IndexedDB rolls it back: the set stays open and nothing advances.',
    'afterSet.afterSet is asked before each set is saved, from the day as it was (src/domain/afterSet.ts).',
  ],
  async run(h) {
    const pid = await h.command('repo.createProgram', { name: 'w1 program', weeks: 2, isTemplate: false }, () => createProgram({ name: 'w1 program', weeks: 2, isTemplate: false }));
    const push = await h.command('repo.addDay', { programId: pid, name: 'push', type: 'strength' }, () => addDay(pid, 'push', 'strength'));
    const pull = await h.command('repo.addDay', { programId: pid, name: 'pull', type: 'strength' }, () => addDay(pid, 'pull', 'strength'));
    const fly: ExerciseInput = { name: 'cable fly', metric: 'weight_reps', repRange: '12-15', defaultSets: 2, startWeight: 11.25, progression: { type: 'double_progression', increment: 1.25, unit: 'kg' }, restSeconds: 60 };
    const bench = { ...BENCH, defaultSets: 2 };
    const a = await h.command('repo.addExercise', { dayId: push, input: bench }, () => addExercise(push, bench));
    const b = await h.command('repo.addExercise', { dayId: push, input: fly }, () => addExercise(push, fly));
    await h.command('repo.addExercise', { dayId: pull, input: ROW }, () => addExercise(pull, ROW));
    await h.command('repo.setSupersetWithNext', { exerciseId: a, link: true }, () => setSupersetWithNext(a, true));
    await h.command('repo.setActiveProgram', { id: pid }, () => setActiveProgram(pid));
    const a1 = planIdFor(a, 1, 1);
    const a2 = planIdFor(a, 1, 2);
    const b1 = planIdFor(b, 1, 1);
    const b2 = planIdFor(b, 1, 2);
    await h.command('repo.setGoalOverride', { planId: a1, values: { weight: 25, reps: 10 }, scope: 'week' }, () => setGoalOverride(a1, { weight: 25, reps: 10 }, 'week'));
    await h.command('repo.setGoalOverride', { planId: b1, values: { reps: 14 }, scope: 'future' }, () => setGoalOverride(b1, { reps: 14 }, 'future'));
    await h.query('views.dayView', { programId: pid, dayId: push, week: 1 }, () => dayView(pid, push, 1));
    await h.command('workout.startWorkout', { programId: pid, dayId: push, week: 1 }, () => startWorkout(pid, push, 1));

    await h.query('afterSet.afterSet', { programId: pid, dayId: push, week: 1, planId: a1 }, () => afterSetView(pid, push, 1, a1));
    await log(h, a1, { weight: 25, reps: 10 });
    await h.query('afterSet.afterSet', { programId: pid, dayId: push, week: 1, planId: b1 }, () => afterSetView(pid, push, 1, b1));
    const undo = await h.command('undo.undoable(repo.logSet)', { planId: b1, actual: { weight: 11.25, reps: 14 } }, () => undoable(() => logSet(b1, { weight: 11.25, reps: 14 })), { view: () => ({ undo: 'kept for the next step' }) });
    await h.checkpoint('round 1 logged');
    await h.command('undo.undo', { of: 'the previous undoable(repo.logSet)' }, () => undo.undo());
    await h.query('views.dayView', { programId: pid, dayId: push, week: 1 }, () => dayView(pid, push, 1));
    await log(h, b1, { weight: 11.25, reps: 15 });

    await h.command(
      'repo.tx(repo.logSet + injected failure)',
      { planId: a2, actual: { weight: 22.5, reps: 12 }, failure: 'injected write failure' },
      () =>
        tx(async () => {
          await logSet(a2, { weight: 22.5, reps: 12 });
          throw new Error('injected write failure');
        }),
      { expectError: true },
    );
    await h.query('views.dayView', { programId: pid, dayId: push, week: 1 }, () => dayView(pid, push, 1));
    await h.query('afterSet.afterSet', { programId: pid, dayId: push, week: 1, planId: a2 }, () => afterSetView(pid, push, 1, a2));
    await log(h, a2, { weight: 22.5, reps: 12 });
    await h.query('afterSet.afterSet', { programId: pid, dayId: push, week: 1, planId: b2 }, () => afterSetView(pid, push, 1, b2));
    await log(h, b2, { weight: 11.25, reps: 15 });
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: (w) => w && { id: w.id, activeMs: w.activeMs } });
    await h.query('views.dayView', { programId: pid, dayId: push, week: 2 }, () => dayView(pid, push, 2));
    await h.query('views.programView', { programId: pid }, () => programView(pid));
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
    await h.query('views.programView', { programId: pid }, () => programView(pid));

    for (const s of [1, 2, 3]) await log(h, planIdFor(squat, 1, s), { weight: 82.5, reps: s === 3 ? 8 : 5, ...(s === 3 ? { type: 'amrap' as const } : {}) });
    await h.query('views.dayView', { programId: pid, dayId: lower, week: 2 }, () => dayView(pid, lower, 2));

    await h.command('repo.changeSetCount', { exerciseId: bench, week: 1, delta: 1, scope: 'week' }, () => changeSetCount(bench, 1, 1, 'week'));
    await h.command('repo.changeSetCount', { exerciseId: bench, week: 2, delta: 1, scope: 'future' }, () => changeSetCount(bench, 2, 1, 'future'));
    const s4 = planIdFor(bench, 1, 4);
    await log(h, s4, { weight: 20, reps: 12 });
    await h.command('repo.removeSet', { planId: s4, scope: 'week' }, () => removeSet(s4, 'week'));
    await h.command('repo.changeSetCount', { exerciseId: bench, week: 1, delta: 1, scope: 'week' }, () => changeSetCount(bench, 1, 1, 'week'));
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 1 }, () => dayView(pid, upper, 1));

    const row2 = planIdFor(row, 2, 1);
    await h.command('repo.setGoalOverride', { planId: row2, values: { weight: 45 }, scope: 'future' }, () => setGoalOverride(row2, { weight: 45 }, 'future'));
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 3 }, () => dayView(pid, upper, 3));
    await h.command('repo.clearGoalOverride', { planId: row2 }, () => clearGoalOverride(row2));
    const rowInput = await inputOf(row, { defaultSets: 4 });
    await h.command('repo.updateExercise', { id: row, input: rowInput }, () => updateExercise(row, rowInput));

    await h.command('repo.addWeek', { programId: pid }, () => addWeek(pid));
    await h.command('repo.removeLastWeek', { programId: pid }, () => removeLastWeek(pid));
    await h.command('repo.addCycles', { programId: pid, cycles: 1 }, () => addCycles(pid, 1));
    await h.command('repo.addCycles', { programId: pid, cycles: 40 }, () => addCycles(pid, 40), { expectError: true });

    await h.command('repo.archiveExercise', { id: plank }, () => archiveExercise(plank));
    await h.query('views.programView', { programId: pid }, () => programView(pid));
    await h.command('repo.restoreExercise', { id: plank }, () => restoreExercise(plank));
    await h.command('repo.addExercise', { dayId: lower, input: { ...PLANK, name: 'side plank' }, weeks: { from: 2, until: 3 } }, () => addExercise(lower, { ...PLANK, name: 'side plank' }, { from: 2, until: 3 }));
    await h.query('views.dayView', { programId: pid, dayId: lower, week: 2 }, () => dayView(pid, lower, 2));
    await h.query('views.programView', { programId: pid }, () => programView(pid));
  },
};

const states: CaseDef = {
  name: 'program-states',
  title: 'Program states: active per type, up next, ended, reopened, inactive, type change, drafts',
  journeys: ['several-programs', 'new-program', 'delete-program'],
  zone: 'America/Los_Angeles',
  start: '2026-04-10T12:00',
  async setup(h) {
    await h.command('templates.createFromTemplate', { template: PARITY_TEMPLATE, name: 'block a' }, () => createFromTemplate(PARITY_TEMPLATE, 'block a'));
    await h.command('templates.createFromTemplate', { template: PARITY_TEMPLATE, name: 'block b' }, () => createFromTemplate(PARITY_TEMPLATE, 'block b'));
    await h.command('repo.createProgram', { name: 'zone 2', weeks: 2, isTemplate: false, type: 'cardio' }, () => createProgram({ name: 'zone 2', weeks: 2, isTemplate: false, type: 'cardio' }));
  },
  async run(h) {
    const byName = async (n: string) => (await db.programs.toArray()).find((p) => p.name === n)!.id;
    const a = await byName('block a');
    const b = await byName('block b');
    const c = await byName('zone 2');
    await h.query('repo.listPrograms', {}, programsView);
    await h.command('repo.setActiveProgram', { id: a }, () => setActiveProgram(a));
    await h.command('repo.queueNext', { id: b }, () => queueNext(b));
    await h.command('repo.setActiveProgram', { id: c }, () => setActiveProgram(c));
    await h.query('repo.listPrograms', {}, programsView);
    await h.command('repo.endProgram', { id: a }, () => endProgram(a));
    await h.query('repo.getActivePrograms', {}, async () => (await getActivePrograms()).map((e) => e.program.id));
    await h.command('repo.reopenProgram', { id: a }, () => reopenProgram(a));
    await h.query('repo.listPrograms', {}, programsView);
    await h.command('repo.setInactive', { id: b }, () => setInactive(b));
    await h.command('repo.setProgramType', { id: b, type: 'mobility' }, () => setProgramType(b, 'mobility'));
    const d = await h.command('repo.createProgram', { name: 'draft block', weeks: 4, isTemplate: false, draft: true }, () => createProgram({ name: 'draft block', weeks: 4, isTemplate: false, draft: true }));
    await h.query('repo.listDrafts', {}, async () => (await listDrafts()).map((p) => p.id));
    await h.command('repo.finishDraft', { id: d, makeActive: true }, () => finishDraft(d, true));
    await h.command('repo.finishDraft', { id: d, makeActive: true }, () => finishDraft(d, true), { expectError: true });
    await h.query('repo.listPrograms', {}, programsView);
  },
};

const recommendations: CaseDef = {
  name: 'recommendations-next-goals',
  title: 'Next goals after logging (double progression, fixed increment, amrap last set), records from earlier days, and start-weight recommendations for the next program',
  journeys: ['W1', 'history', 'new-program', 'log-workout'],
  zone: 'Australia/Sydney',
  start: '2026-08-03T06:30',
  notes: ['Fractional kilogram weights and increments throughout (22.5 + 2.5, 41.25 + 1.25).'],
  async setup(h) {
    await parityProgram(h, 'block 1');
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const bench = await exerciseNamed(upper, BENCH.name);
    const row = await exerciseNamed(upper, ROW.name);
    // Week 1: bench at the top of the range on every set (bump), row in range (fixed increment anyway).
    for (const s of [1, 2, 3]) await log(h, planIdFor(bench, 1, s), { weight: 22.5, reps: 12 });
    for (const s of [1, 2, 3]) await log(h, planIdFor(row, 1, s), { weight: 41.25, reps: s === 3 ? 9 : 12 });
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 2 }, () => dayView(pid, upper, 2));
    // Two days later: a heavier set is a record; the first set back is compared with earlier days only.
    h.at('2026-08-05T06:30');
    const b21 = planIdFor(bench, 2, 1);
    await h.command('stats.logSetWithOutcome', { planId: b21, actual: { weight: 25, reps: 10 } }, () => logSetWithOutcome(b21, { weight: 25, reps: 10 }));
    const b22 = planIdFor(bench, 2, 2);
    await h.command('stats.logSetWithOutcome', { planId: b22, actual: { weight: 25, reps: 7 } }, () => logSetWithOutcome(b22, { weight: 25, reps: 7 }));
    const b23 = planIdFor(bench, 2, 3);
    await h.command('stats.logSetWithOutcome', { planId: b23, actual: { weight: 25, reps: 6 } }, () => logSetWithOutcome(b23, { weight: 25, reps: 6 }));
    for (const s of [1, 2, 3]) await log(h, planIdFor(row, 2, s), { weight: 42.5, reps: 15 });
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 3 }, () => dayView(pid, upper, 3));
    await h.command('repo.endProgram', { id: pid }, () => endProgram(pid));
    const recs = await h.query('repo.recommendationsFor', { sourceId: pid, finishedId: pid }, () => recommendationsFor(pid, pid), {
      view: (r) => r.map((x) => ({ exerciseId: x.exercise.id, matched: x.matched?.id, rec: x.rec })),
    });
    const startWeights = Object.fromEntries(recs.map((r) => [r.exercise.id, r.rec.weight]));
    const next = await h.command('repo.copyProgram', { sourceId: pid, opts: { name: 'block 2', isTemplate: false, startWeights } }, () => copyProgram(pid, { name: 'block 2', isTemplate: false, startWeights }));
    const nextUpper = await dayNamed(next, 'upper a');
    await h.query('views.dayView', { programId: next, dayId: nextUpper, week: 1 }, () => dayView(next, nextUpper, 1));
    await h.query('views.logsOf', { programId: pid }, () => logsOf(pid));
  },
};

export const PROGRAM_CASES: CaseDef[] = [w1, regenerate, states, recommendations];
