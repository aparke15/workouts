import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it, vi } from 'vitest';
import { TICK_MS, idAt, recordedForm, snapshotRows, withCaseEnvironment } from '../../scripts/parity/harness';
import { db } from '../../src/db/db';
import {
  addDay, addExercise, changeSetCount, createProgram, logSet, regenerate, removeSet, setActiveProgram, setGoalOverride,
  setSupersetWithNext, updateExercise, type ExerciseInput,
} from '../../src/db/repo';
import { quickSwap } from '../../src/db/swap';
import { planIdFor } from '../../src/domain/ids';
import type { Exercise, ID } from '../../src/domain/types';

/*
 * Web's updateExercise on synthetic programs: the rows before, the input, and the rows after.
 * ExerciseEditTests.swift runs the same edits on the iPhone and expects the same rows, times and
 * new ids. After a deliberate change to the web rule, record them again with
 * EXERCISE_EDITS_WRITE=1 pnpm test ios/scripts/exercise-edits.test.ts
 */
const FILE = new URL('../WorkoutKit/Tests/WorkoutKitTests/AccountCases/exercise-edits.json', import.meta.url);

const PRESS: ExerciseInput = {
  name: 'Press', metric: 'weight_reps', repRange: '8-12', defaultSets: 3, startWeight: 60, restSeconds: 90,
  progression: { type: 'double_progression', increment: 2.5, unit: 'kg' },
};
const TABATA = { repeat: 1, restBetween: 0, blocks: [{ kind: 'tabata' as const, work: 20, rest: 10, rounds: 8 }] };

interface Block { program: ID; day: ID; press: ID; row: ID }
type Edit = (at: Block) => Promise<{ exercise: ID; patch: Partial<ExerciseInput> }>;

let clock = 1_800_000_000_000;
let tick = () => {};

/** Three weeks: Press and Row on one day, Squat on another so a week stays open after the first day. */
async function block(draft = false): Promise<Block> {
  const program = await createProgram({ name: 'Block', weeks: 3, isTemplate: false, ...(draft ? { draft: true } : {}) });
  const day = await addDay(program, 'Upper', 'strength');
  const lower = await addDay(program, 'Lower', 'strength');
  const press = await addExercise(day, PRESS);
  const row = await addExercise(day, { ...PRESS, name: 'Row', startWeight: 40 });
  await addExercise(lower, { ...PRESS, name: 'Squat', defaultSets: 1 });
  if (!draft) await setActiveProgram(program);
  return { program, day, press, row };
}

async function finishWeek(program: ID, week: number, reps = 12) {
  for (const plan of await db.setPlans.where('programId').equals(program).toArray()) {
    tick();
    if (plan.week === week && plan.deletedAt === undefined) await logSet(plan.id, { weight: 60, reps });
  }
}

const press = (patch: Partial<ExerciseInput>, before: (at: Block) => Promise<unknown> = async () => {}): Edit => async (at) => {
  await before(at);
  return { exercise: at.press, patch };
};
const logTwo = async (at: Block) => {
  await logSet(planIdFor(at.press, 1, 1), { weight: 60, reps: 12 });
  tick();
  await logSet(planIdFor(at.press, 1, 2), { weight: 60, reps: 10 });
};
/** One goal for week 2 alone and one that carries on, each with the time it was chosen (docs/adr/0012). */
const chooseGoals = async (at: Block) => {
  await setGoalOverride(planIdFor(at.press, 2, 1), { weight: 70, reps: 6 }, 'week');
  await setGoalOverride(planIdFor(at.press, 1, 2), { weight: 65 }, 'future');
  for (const plan of await db.setPlans.toArray()) {
    if (plan.override) await db.setPlans.put({ ...plan, overrideAt: clock - 5000 } as typeof plan);
  }
};
const varyCounts = async (at: Block) => {
  await changeSetCount(at.press, 1, 1, 'week');
  await changeSetCount(at.press, 2, -1, 'week');
  await changeSetCount(at.press, 3, 2, 'week');
};

const CASES: Record<string, Edit> = {
  'rest, notes and starting weight before anything is logged': press({ restSeconds: 150, notes: 'Slow', startWeight: 65 }),
  'clears what the form leaves empty': press(
    { startWeight: undefined, notes: undefined, lastSet: undefined, perSide: undefined, bar: undefined },
    (at) => db.exercises.update(at.press, { notes: 'Old', lastSet: 'amrap', perSide: { weight: true }, bar: 'ez' })),
  'keeps the goals of a current week with logged sets': press({ startWeight: 80, repRange: '4-6' }, logTwo),
  'keeps finished weeks and changes the rest': press({ startWeight: 80, repRange: '4-6' }, async (at) => {
    await finishWeek(at.program, 1);
    await logSet(planIdFor(at.press, 2, 1), { weight: 62.5, reps: 9 });
  }),
  'keeps goals set by hand and the time they were chosen': press({ startWeight: 80, repRange: '4-6' }, chooseGoals),
  'keeps goals set by hand for sets that stay': press({ defaultSets: 2, startWeight: 50 }, chooseGoals),
  'more sets with two already logged': press({ defaultSets: 5 }, logTwo),
  'fewer sets than are already logged': press({ defaultSets: 1 }, logTwo),
  'no sets': press({ defaultSets: 0 }),
  'a new set count drops the counts of this week and later ones': press({ defaultSets: 5 }, async (at) => {
    await varyCounts(at);
    await finishWeek(at.program, 1);
  }),
  'the same set count keeps every week’s own': press({ restSeconds: 30 }, varyCounts),
  'a removed set that was logged gives its slot a new id': press({ defaultSets: 4 }, async (at) => {
    await logTwo(at);
    await logSet(planIdFor(at.press, 1, 3), { weight: 60, reps: 8 });
    await removeSet(planIdFor(at.press, 1, 3), 'week');
  }),
  'weight to time': press({ metric: 'time', repRange: '30s-45s', startWeight: undefined, bar: undefined }, async (at) => {
    await db.exercises.update(at.press, { perSide: { weight: true, amount: true } });
    await logTwo(at);
    await chooseGoals(at);
  }),
  'weight to reps': press({ metric: 'reps_only', repRange: '8-15', startWeight: undefined }, logTwo),
  'weight to an interval timer': press(
    { metric: 'interval', repRange: 'tabata 20/10 × 8', startWeight: undefined, defaultSets: 1, timer: TABATA }, logTwo),
  'an interval timer to weight': async (at) => {
    const timer = await addExercise(at.day, { ...PRESS, name: 'Sprint', metric: 'interval', repRange: 'tabata', startWeight: undefined, timer: TABATA });
    return { exercise: timer, patch: { metric: 'weight_reps', repRange: '8-12', startWeight: 20, timer: undefined } };
  },
  'a longer interval timer': async (at) => {
    const timer = await addExercise(at.day, { ...PRESS, name: 'Sprint', metric: 'interval', repRange: 'tabata', startWeight: undefined, timer: TABATA });
    return { exercise: timer, patch: { timer: { ...TABATA, repeat: 2, restBetween: 60 }, repRange: '2 × tabata' } };
  },
  'kg to lb': press({ progression: { type: 'double_progression', increment: 5, unit: 'lb' }, startWeight: 135 }, async (at) => {
    await finishWeek(at.program, 1);
  }),
  'the unit alone keeps the numbers': press({ progression: { type: 'double_progression', increment: 2.5, unit: 'lb' } }),
  'weekly steps instead of earned ones': press({ progression: { type: 'fixed_increment', increment: 1.25, unit: 'kg' } }, logTwo),
  'a bigger step after a week that earned one': press({ progression: { type: 'double_progression', increment: 5, unit: 'kg' } },
    (at) => finishWeek(at.program, 1)),
  'a new name': press({ name: 'Dumbbell press' }, logTwo),
  'one of a superset': press({ defaultSets: 4, name: 'Dip' }, async (at) => {
    await setSupersetWithNext(at.press, true);
    await logTwo(at);
  }),
  'the planned exercise after a quick swap': press({ startWeight: 70, restSeconds: 60 }, async (at) => {
    await logTwo(at);
    await quickSwap(at.press, 1, 'Push-up', 0);
  }),
  'the planned exercise’s set count after a quick swap': press({ defaultSets: 4 }, async (at) => {
    await logTwo(at);
    await quickSwap(at.press, 1, 'Push-up', 0);
  }),
  'the quick swap itself': async (at) => {
    await logTwo(at);
    return { exercise: await quickSwap(at.press, 1, 'Push-up', 5), patch: { defaultSets: 2, startWeight: 10 } };
  },
  'one that hasn’t started yet': async (at) => {
    const late = await addExercise(at.day, { ...PRESS, name: 'Fly' }, { from: 2 });
    return { exercise: late, patch: { defaultSets: 2, startWeight: 12.5 } };
  },
  'one that started in an earlier week': async (at) => {
    await finishWeek(at.program, 1);
    const late = await addExercise(at.day, { ...PRESS, name: 'Fly' });
    await finishWeek(at.program, 2, 9);
    return { exercise: late, patch: { defaultSets: 4, startWeight: 12.5 } };
  },
  'fields from a newer version stay': press({ restSeconds: 45 }, (at) => db.exercises.put({
    ...PRESS, id: at.press, programId: at.program, dayId: at.day, order: 0, weekSetCounts: {}, activeFromWeek: 1,
    createdAt: clock, updatedAt: clock, future: { kept: true },
  } as Exercise)),
};
CASES['a draft: set count, metric and name'] = press({ name: 'Plank', metric: 'time', repRange: '45s', defaultSets: 2, startWeight: undefined });
CASES['a draft: starting weight and sets with goals set by hand'] = press({ startWeight: 30, defaultSets: 4 }, chooseGoals);

type Rows = Awaited<ReturnType<typeof snapshotRows>>['space'];
const rows = (space: Rows) => Object.entries(space).flatMap(([kind, list]) => list.map((row) => JSON.stringify({ kind, row: recordedForm(row) })));

async function record(name: string, edit: Edit) {
  let ids = 0;
  let drawn: string[] = [];
  return withCaseEnvironment('UTC', () => { const id = idAt(++ids); drawn.push(id); return id; }, async () => {
    clock = 1_800_000_000_000;
    tick = () => vi.setSystemTime((clock += TICK_MS));
    tick();
    const { exercise, patch } = await edit(await block(name.startsWith('a draft:')));
    // A slot left out of step by the seed is not the edit's doing.
    for (const program of await db.programs.toArray()) await regenerate(program.id);
    const before = (await snapshotRows()).space;
    const e = (await db.exercises.get(exercise))!;
    const input = {
      name: e.name, metric: e.metric, repRange: e.repRange, defaultSets: e.defaultSets, startWeight: e.startWeight,
      progression: e.progression, restSeconds: e.restSeconds, timer: e.timer, perSide: e.perSide, bar: e.bar,
      notes: e.notes, lastSet: e.lastSet, ...patch,
    };
    tick();
    drawn = [];
    await updateExercise(exercise, input);
    // Only the rows the edit wrote. Swift checks that every other row is as it was.
    const seeded = new Set(rows(before));
    const written = rows((await snapshotRows()).space).filter((row) => !seeded.has(row)).map((row) => JSON.parse(row) as unknown);
    return recordedForm({ name, at: clock, exercise, input, ids: drawn, before, written });
  });
}

it('records what web leaves after editing an exercise', async () => {
  const cases = [];
  for (const [name, edit] of Object.entries(CASES)) cases.push(await record(name, edit));
  const text = `[\n${cases.map((c) => JSON.stringify(c)).join(',\n')}\n]\n`;
  if (process.env.EXERCISE_EDITS_WRITE) writeFileSync(FILE, text);
  expect(text).toBe(readFileSync(FILE, 'utf8'));
});
