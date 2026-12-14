import { SHOWN_SPACE, db, setSetting } from '../../../src/db/db';
import { setExerciseNote } from '../../../src/db/notes';
import { pastOneOffs, startOneOff } from '../../../src/db/oneOff';
import { addExercise, setSupersetWithNext, type ExerciseInput } from '../../../src/db/repo';
import { quickSwap, swap, unswap } from '../../../src/db/swap';
import { activeMs, currentSession, deleteWorkout, discardWorkout, finishWorkout, pauseWorkout, resumeWorkout, startWorkout, storedSession, updateWorkoutTimes } from '../../../src/db/workout';
import { dayKey, trainingByDay } from '../../../src/domain/calendar';
import { planIdFor } from '../../../src/domain/ids';
import { ONE_OFFS_ID, ONE_OFF_WEEK } from '../../../src/domain/oneOff';
import { weekStart } from '../../../src/domain/stats';
import type { ID, Workout } from '../../../src/domain/types';
import { fromLocalInput, retime, timesProblem, toLocalInput } from '../../../src/domain/workoutTimes';
import type { CaseDef, Harness } from '../harness';
import { BENCH, LUNGE, ROW, SQUAT, dayNamed, dayView, exerciseNamed, logsOf } from '../views';
import { log, parityProgram } from './program';

/** The calendar as src/ui/screens/Calendar.tsx reads it: every table, through trainingByDay. */
export const calendar = (h: Harness) =>
  h.query('calendar.trainingByDay', { from: 'every workout, day, program, exercise and set log' }, async () => {
    const [workouts, days, programs, exercises, logs] = await Promise.all([db.workouts.toArray(), db.days.toArray(), db.programs.toArray(), db.exercises.toArray(), db.setLogs.toArray()]);
    return trainingByDay({ workouts, days, programs, exercises, logs });
  });

const session = (h: Harness) => h.query('workout.currentSession', {}, () => currentSession());
const active = (h: Harness) =>
  h.query('workout.activeMs', { session: 'current', at: 'now' }, async () => {
    const s = await currentSession();
    return s && activeMs(s);
  });
const workoutView = (w: Workout | undefined) => w && { id: w.id, startedAt: w.startedAt, endedAt: w.endedAt, activeMs: w.activeMs };
const space = (id: string) => JSON.stringify({ id, name: `space ${id}`, role: 'trainer', personal: id === 'space-a', members: 1 });

const w2: CaseDef = {
  name: 'w2-workout-timing-pause-resume',
  title: 'W2: start 10:00, pause 10:03, resume 10:05, finish 10:10 is eight active minutes; a session shows only in the space it started in; finishing while paused ends at the pause',
  journeys: ['W2', 'timers', 'log-workout', 'switch'],
  zone: 'America/New_York',
  start: '2026-05-12T09:50',
  notes: [
    'The session is local state (settings key workout.current), never synced; sync.space is the shown space (src/db/db.ts SHOWN_SPACE).',
    'Rest-timer deadlines and alerts live in the UI (src/ui), not src/domain or src/db: not covered here.',
  ],
  async setup(h) {
    await parityProgram(h, 'w2');
    await h.command('db.setSetting', { key: SHOWN_SPACE, value: space('space-a') }, () => setSetting(SHOWN_SPACE, space('space-a')));
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, BENCH.name);
    h.at('2026-05-12T10:00');
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    h.at('2026-05-12T10:02');
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 10 });
    h.at('2026-05-12T10:03');
    await h.command('workout.pauseWorkout', {}, () => pauseWorkout());
    h.at('2026-05-12T10:04');
    await active(h);
    await h.command('workout.pauseWorkout', { again: true }, () => pauseWorkout());
    h.at('2026-05-12T10:05');
    await h.command('workout.resumeWorkout', {}, () => resumeWorkout());
    h.at('2026-05-12T10:07');
    await active(h);
    await h.command('db.setSetting', { key: SHOWN_SPACE, value: space('space-b') }, () => setSetting(SHOWN_SPACE, space('space-b')));
    await session(h);
    await h.query('workout.storedSession', {}, () => storedSession());
    await h.command('workout.finishWorkout', { inAnotherSpace: true }, () => finishWorkout(), { view: workoutView });
    await h.command('db.setSetting', { key: SHOWN_SPACE, value: space('space-a') }, () => setSetting(SHOWN_SPACE, space('space-a')));
    await session(h);
    h.at('2026-05-12T10:10');
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: workoutView });
    await session(h);

    h.at('2026-05-12T18:00');
    await h.command('workout.startWorkout', { programId: pid, dayId: lower, week: 1 }, () => startWorkout(pid, lower, 1));
    h.at('2026-05-12T18:20');
    await h.command('workout.pauseWorkout', {}, () => pauseWorkout());
    h.at('2026-05-12T18:45');
    await h.command('workout.finishWorkout', { whilePaused: true }, () => finishWorkout(), { view: workoutView });
    await calendar(h);
  },
};

const curl: ExerciseInput = { name: 'dumbbell curl', metric: 'weight_reps', repRange: '10-12', defaultSets: 2, startWeight: 10, progression: { type: 'none', increment: 0, unit: 'kg' }, restSeconds: 60 };

const w3: CaseDef = {
  name: 'w3-quick-swap-give-back-discard',
  title: 'W3: quick swap midway, give it back, swap again and log on the replacement; permanent swap; discard a separate session and a one-off',
  journeys: ['W3', 'log-workout', 'one-off', 'notes'],
  zone: 'Europe/London',
  start: '2026-09-14T17:00',
  notes: ['A quick swap replacement has swapOf = the planned exercise and runs this week only; giving back restores the planned set count (src/db/swap.ts).'],
  async setup(h) {
    await parityProgram(h, 'w3');
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, BENCH.name);
    const row = await exerciseNamed(upper, ROW.name);
    const squat = await exerciseNamed(lower, SQUAT.name);
    const lunge = await exerciseNamed(lower, LUNGE.name);

    h.at('2026-09-14T17:30');
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 11 });
    const r1 = await h.command('swap.quickSwap', { exerciseId: bench, week: 1, name: 'incline dumbbell press', startWeight: 20 }, () => quickSwap(bench, 1, 'incline dumbbell press', 20));
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 1 }, () => dayView(pid, upper, 1));
    await h.command('swap.unswap', { replacementId: r1 }, () => unswap(r1));
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 1 }, () => dayView(pid, upper, 1));
    const r2 = await h.command('swap.quickSwap', { exerciseId: bench, week: 1, name: 'machine chest press', startWeight: 35 }, () => quickSwap(bench, 1, 'machine chest press', 35));
    await log(h, planIdFor(r2, 1, 1), { weight: 35, reps: 12 });
    await log(h, planIdFor(r2, 1, 2), { weight: 37.5, reps: 10 });
    await h.command('swap.unswap', { replacementId: r2 }, () => unswap(r2), { expectError: true });
    await h.command('swap.swap', { exerciseId: r2, name: 'pec deck' }, () => swap(r2, 'pec deck'), { expectError: true });
    await h.command('swap.swap', { exerciseId: row, name: 'chest supported row', startWeight: 30 }, () => swap(row, 'chest supported row', 30));
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 1 }, () => dayView(pid, upper, 1));
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: workoutView });
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 2 }, () => dayView(pid, upper, 2));

    // A separate session on another day, discarded: what was logged before it stays.
    h.at('2026-09-15T07:00');
    await log(h, planIdFor(lunge, 1, 1), { weight: 12.5, reps: 12 });
    h.at('2026-09-15T18:00');
    await h.command('workout.startWorkout', { programId: pid, dayId: lower, week: 1 }, () => startWorkout(pid, lower, 1));
    await log(h, planIdFor(squat, 1, 1), { weight: 82.5, reps: 5 });
    const added = await h.command('repo.addExercise', { dayId: lower, input: curl, weeks: { from: 1, until: 1 } }, () => addExercise(lower, curl, { from: 1, until: 1 }));
    await log(h, planIdFor(added, 1, 1), { weight: 10, reps: 12 });
    await h.command('notes.setExerciseNote', { exerciseId: squat, week: 1, text: 'knees caved on rep 4' }, () => setExerciseNote(squat, 1, 'knees caved on rep 4'));
    await h.command('swap.quickSwap', { exerciseId: lunge, week: 1, name: 'split squat', startWeight: 10 }, () => quickSwap(lunge, 1, 'split squat', 10));
    await h.query('views.dayView', { programId: pid, dayId: lower, week: 1 }, () => dayView(pid, lower, 1));
    await h.command('workout.discardWorkout', {}, () => discardWorkout());
    await h.query('views.dayView', { programId: pid, dayId: lower, week: 1 }, () => dayView(pid, lower, 1));

    // A discarded one-off takes its day with it.
    h.at('2026-09-16T12:00');
    const day = await h.command('oneOff.startOneOff', { input: { name: 'hotel gym' } }, () => startOneOff({ name: 'hotel gym' }));
    const ex = await h.command('repo.addExercise', { dayId: day, input: curl }, () => addExercise(day, curl));
    await log(h, planIdFor(ex, ONE_OFF_WEEK, 1), { weight: 12.5, reps: 10 });
    await h.command('workout.discardWorkout', {}, () => discardWorkout());
    await h.query('oneOff.pastOneOffs', {}, () => pastOneOffs());
    await h.query('views.logsOf', { programId: pid }, () => logsOf(pid));
    await calendar(h);
  },
};

const w4: CaseDef = {
  name: 'w4-finish-early-twice-midnight-edit-delete',
  title: 'W4: end a workout early twice (one workout, open sets skipped) after midnight, edit its times back across midnight, refuse bad times, delete it and keep its sets',
  journeys: ['W4', 'edit-workout', 'history', 'log-workout'],
  zone: 'America/New_York',
  start: '2026-10-30T22:00',
  async setup(h) {
    await parityProgram(h, 'w4');
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const bench = await exerciseNamed(upper, BENCH.name);
    h.at('2026-10-30T23:40');
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    h.at('2026-10-30T23:45');
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    h.at('2026-10-31T00:15');
    const w = await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: workoutView });
    h.at('2026-10-31T00:16');
    await h.command('workout.finishWorkout', { again: true }, () => finishWorkout(), { view: workoutView });
    await h.query('views.dayView', { programId: pid, dayId: upper, week: 1 }, () => dayView(pid, upper, 1));
    await calendar(h);
    const id = w!.id;
    const back = h.ms('2026-10-30T23:59');
    await h.command('workout.updateWorkoutTimes', { id, change: { endedAt: back } }, () => updateWorkoutTimes(id, { endedAt: back }), { view: workoutView });
    await calendar(h);
    const later = h.ms('2026-10-31T09:00');
    await h.command('workout.updateWorkoutTimes', { id, change: { endedAt: later } }, () => updateWorkoutTimes(id, { endedAt: later }), { expectError: true });
    await h.command('workout.updateWorkoutTimes', { id, change: { activeMs: 3_600_000 } }, () => updateWorkoutTimes(id, { activeMs: 3_600_000 }), { expectError: true });
    const before = h.ms('2026-10-30T23:30');
    await h.command('workout.updateWorkoutTimes', { id, change: { startedAt: before, activeMs: 1_200_000 } }, () => updateWorkoutTimes(id, { startedAt: before, activeMs: 1_200_000 }), { view: workoutView });
    await h.command('workout.deleteWorkout', { id }, () => deleteWorkout(id));
    await h.command('workout.updateWorkoutTimes', { id, change: { activeMs: 60_000 } }, () => updateWorkoutTimes(id, { activeMs: 60_000 }), { expectError: true });
    await calendar(h);
    await h.query('views.logsOf', { programId: pid }, () => logsOf(pid));
  },
};

const dst: CaseDef = {
  name: 'w4-clocks-dst-and-midnight',
  title: 'Workout clocks across daylight-saving changes (spring forward, fall back) and midnight: active time is real elapsed time, calendar days and inputs are local',
  journeys: ['W4', 'W2', 'edit-workout', 'history'],
  zone: 'America/New_York',
  start: '2026-03-07T20:00',
  notes: [
    'New York springs forward at 2026-03-08 02:00 EST and falls back at 2026-11-01 02:00 EDT.',
    'workoutTimes.fromLocalInput reads a wall time the way JavaScript Date does: a skipped time (02:30 on spring-forward day) moves forward an hour; a repeated one (01:30 on fall-back day) is the first, daylight time.',
  ],
  async setup(h) {
    await parityProgram(h, 'dst');
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    h.at('2026-03-08T01:30');
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    h.at('2026-03-08T03:30');
    const spring = await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: workoutView });
    for (const s of ['2026-03-08T01:59', '2026-03-08T02:30', '2026-03-08T03:00', '2026-11-01T00:59', '2026-11-01T01:30', '2026-11-01T02:00']) {
      await h.check('workoutTimes.fromLocalInput', { value: s }, () => fromLocalInput(s));
    }
    await h.check('workoutTimes.fromLocalInput', { value: 'not a time' }, () => fromLocalInput('not a time'), { view: (n) => (Number.isNaN(n) ? 'NaN' : n) });
    await h.check('workoutTimes.toLocalInput', { t: spring!.startedAt }, () => toLocalInput(spring!.startedAt));
    await h.check('workoutTimes.toLocalInput', { t: spring!.endedAt }, () => toLocalInput(spring!.endedAt));
    const start = fromLocalInput('2026-03-08T01:00');
    await h.check('workoutTimes.retime', { w: workoutView(spring), change: { startedAt: start } }, () => retime(spring!, { startedAt: start }));
    await h.command('workout.updateWorkoutTimes', { id: spring!.id, change: { startedAt: start } }, () => updateWorkoutTimes(spring!.id, { startedAt: start }), { view: workoutView });
    await h.check('workoutTimes.timesProblem', { t: { startedAt: 10, endedAt: 5, activeMs: 0 }, at: 20 }, () => timesProblem({ startedAt: 10, endedAt: 5, activeMs: 0 }, 20));
    await h.check('workoutTimes.timesProblem', { t: { startedAt: 0, endedAt: 8 * 86_400_000, activeMs: 8 * 86_400_000 }, at: 9 * 86_400_000 }, () =>
      timesProblem({ startedAt: 0, endedAt: 8 * 86_400_000, activeMs: 8 * 86_400_000 }, 9 * 86_400_000),
    );

    h.at('2026-11-01T00:50');
    await h.command('workout.startWorkout', { programId: pid, dayId: lower, week: 1 }, () => startWorkout(pid, lower, 1));
    // 01:20 after the clocks went back: an hour and a half later.
    h.atMs(h.ms('2026-11-01T00:50') + 90 * 60_000);
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: workoutView });
    for (const t of ['2026-03-07T23:59', '2026-03-08T00:00', '2026-11-01T23:59']) await h.check('calendar.dayKey', { local: t }, () => dayKey(h.ms(t)));
    for (const t of ['2026-03-10T12:00', '2026-11-03T12:00']) await h.check('stats.weekStart', { local: t }, () => weekStart(h.ms(t)));
    await calendar(h);
  },
};

const oneOff: CaseDef = {
  name: 'one-off-days',
  title: 'One-off workouts: a blank one with a superset, finished; another started from it (heaviest weights, new superset id), ended early',
  journeys: ['one-off', 'superset', 'W3', 'log-workout'],
  zone: 'Asia/Kolkata',
  start: '2026-01-20T06:00',
  notes: [`The one-offs program has the fixed id "${ONE_OFFS_ID}" and a single week (${ONE_OFF_WEEK}); each one-off is a day of it (src/domain/oneOff.ts).`],
  async run(h) {
    const day1 = await h.command('oneOff.startOneOff', { input: { name: 'hotel gym' } }, () => startOneOff({ name: 'hotel gym' }));
    const goblet: ExerciseInput = { name: 'goblet squat', metric: 'weight_reps', repRange: '10-12', defaultSets: 2, startWeight: 16, progression: { type: 'none', increment: 0, unit: 'kg' }, restSeconds: 75 };
    const press: ExerciseInput = { name: 'dumbbell shoulder press', metric: 'weight_reps', repRange: '8-10', defaultSets: 2, startWeight: 12.5, progression: { type: 'none', increment: 0, unit: 'kg' }, restSeconds: 90 };
    const g = await h.command('repo.addExercise', { dayId: day1, input: goblet }, () => addExercise(day1, goblet));
    const p = await h.command('repo.addExercise', { dayId: day1, input: press }, () => addExercise(day1, press));
    await h.command('repo.setSupersetWithNext', { exerciseId: g, link: true }, () => setSupersetWithNext(g, true));
    await log(h, planIdFor(g, 1, 1), { weight: 16, reps: 12 });
    await log(h, planIdFor(p, 1, 1), { weight: 12.5, reps: 10 });
    await log(h, planIdFor(g, 1, 2), { weight: 17.5, reps: 10 });
    await log(h, planIdFor(p, 1, 2), { weight: 13.75, reps: 8 });
    h.at('2026-01-20T06:50');
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: workoutView });
    h.at('2026-01-22T06:00');
    await h.query('oneOff.pastOneOffs', {}, () => pastOneOffs());
    const day2 = await h.command('oneOff.startOneOff', { input: { name: '  ', from: day1 } }, () => startOneOff({ name: '  ', from: day1 }));
    await h.query('views.dayView', { programId: ONE_OFFS_ID, dayId: day2, week: ONE_OFF_WEEK }, () => dayView(ONE_OFFS_ID, day2, ONE_OFF_WEEK));
    const g2 = (await db.exercises.where('dayId').equals(day2).sortBy('order'))[0]!.id as ID;
    await log(h, planIdFor(g2, 1, 1), { weight: 17.5, reps: 12 });
    h.at('2026-01-22T06:20');
    await h.command('workout.finishWorkout', { early: true }, () => finishWorkout(), { view: workoutView });
    await h.query('oneOff.pastOneOffs', {}, () => pastOneOffs());
    await calendar(h);
  },
};

export const WORKOUT_CASES: CaseDef[] = [w2, w3, w4, dst, oneOff];
