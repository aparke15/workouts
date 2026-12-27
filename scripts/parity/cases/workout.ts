import { SHOWN_SPACE, db } from '../../../src/db/db';
import type { ExerciseInput } from '../../../src/db/repo';
import { planIdFor } from '../../../src/domain/ids';
import { ONE_OFFS_ID, ONE_OFF_WEEK } from '../../../src/domain/oneOff';
import type { ID, Workout } from '../../../src/domain/types';
import type { CaseDef, Harness } from '../harness';
import { BENCH, LUNGE, ROW, SQUAT, dayNamed, exerciseNamed } from '../views';
import { log, parityProgram } from './program';

/** The calendar as src/ui/screens/Calendar.tsx reads it: every table, through trainingByDay. */
export const calendar = (h: Harness) => h.do('views.calendar');

const session = (h: Harness) => h.do('workout.currentSession');
const active = (h: Harness) => h.do('workout.activeMs');
const view = (h: Harness, programId: ID, dayId: ID, week: number) => h.do('views.dayView', { programId, dayId, week });
const finish = (h: Harness, note?: string) => h.do<Workout | undefined>('workout.finishWorkout', {}, { note });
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
    await h.do('db.setSetting', { key: SHOWN_SPACE, value: space('space-a') });
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, BENCH.name);
    h.at('2026-05-12T10:00');
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    h.at('2026-05-12T10:02');
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 10 });
    h.at('2026-05-12T10:03');
    await h.do('workout.pauseWorkout');
    h.at('2026-05-12T10:04');
    await active(h);
    await h.do('workout.pauseWorkout', {}, { note: 'paused again: no change' });
    h.at('2026-05-12T10:05');
    await h.do('workout.resumeWorkout');
    h.at('2026-05-12T10:07');
    await active(h);
    await h.do('db.setSetting', { key: SHOWN_SPACE, value: space('space-b') });
    await session(h);
    await h.do('workout.storedSession');
    await finish(h, 'shown space is not the session’s: nothing to finish here');
    await h.do('db.setSetting', { key: SHOWN_SPACE, value: space('space-a') });
    await session(h);
    h.at('2026-05-12T10:10');
    await finish(h);
    await session(h);

    h.at('2026-05-12T18:00');
    await h.do('workout.startWorkout', { programId: pid, dayId: lower, week: 1 });
    h.at('2026-05-12T18:20');
    await h.do('workout.pauseWorkout');
    h.at('2026-05-12T18:45');
    await finish(h, 'while paused: ends at the pause');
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
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 11 });
    const r1 = await h.do<ID>('swap.quickSwap', { exerciseId: bench, week: 1, name: 'incline dumbbell press', startWeight: 20 });
    await view(h, pid, upper, 1);
    await h.do('swap.unswap', { replacementId: r1 });
    await view(h, pid, upper, 1);
    const r2 = await h.do<ID>('swap.quickSwap', { exerciseId: bench, week: 1, name: 'machine chest press', startWeight: 35 });
    await log(h, planIdFor(r2, 1, 1), { weight: 35, reps: 12 });
    await log(h, planIdFor(r2, 1, 2), { weight: 37.5, reps: 10 });
    await h.do('swap.unswap', { replacementId: r2 }, { expectError: true });
    await h.do('swap.swap', { exerciseId: r2, name: 'pec deck' }, { expectError: true });
    await h.do('swap.swap', { exerciseId: row, name: 'chest supported row', startWeight: 30 });
    await view(h, pid, upper, 1);
    await finish(h);
    await view(h, pid, upper, 2);

    // A separate session on another day, discarded: what was logged before it stays.
    h.at('2026-09-15T07:00');
    await log(h, planIdFor(lunge, 1, 1), { weight: 12.5, reps: 12 });
    h.at('2026-09-15T18:00');
    await h.do('workout.startWorkout', { programId: pid, dayId: lower, week: 1 });
    await log(h, planIdFor(squat, 1, 1), { weight: 82.5, reps: 5 });
    const added = await h.do<ID>('repo.addExercise', { dayId: lower, input: curl, weeks: { from: 1, until: 1 } });
    await log(h, planIdFor(added, 1, 1), { weight: 10, reps: 12 });
    await h.do('notes.setExerciseNote', { exerciseId: squat, week: 1, text: 'knees caved on rep 4' });
    await h.do('swap.quickSwap', { exerciseId: lunge, week: 1, name: 'split squat', startWeight: 10 });
    await view(h, pid, lower, 1);
    await h.do('workout.discardWorkout');
    await view(h, pid, lower, 1);

    // A discarded one-off takes its day with it.
    h.at('2026-09-16T12:00');
    const day = await h.do<ID>('oneOff.startOneOff', { input: { name: 'hotel gym' } });
    const ex = await h.do<ID>('repo.addExercise', { dayId: day, input: curl });
    await log(h, planIdFor(ex, ONE_OFF_WEEK, 1), { weight: 12.5, reps: 10 });
    await h.do('workout.discardWorkout');
    await h.do('oneOff.pastOneOffs');
    await h.do('views.logsOf', { programId: pid });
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
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    h.at('2026-10-30T23:45');
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    h.at('2026-10-31T00:15');
    const w = await finish(h);
    h.at('2026-10-31T00:16');
    await finish(h, 'again: nothing to finish');
    await view(h, pid, upper, 1);
    await calendar(h);
    const id = w!.id;
    const back = h.ms('2026-10-30T23:59');
    await h.do('workout.updateWorkoutTimes', { id, change: { endedAt: back } });
    await calendar(h);
    const later = h.ms('2026-10-31T09:00');
    await h.do('workout.updateWorkoutTimes', { id, change: { endedAt: later } }, { expectError: true });
    await h.do('workout.updateWorkoutTimes', { id, change: { activeMs: 3_600_000 } }, { expectError: true });
    const before = h.ms('2026-10-30T23:30');
    await h.do('workout.updateWorkoutTimes', { id, change: { startedAt: before, activeMs: 1_200_000 } });
    await h.do('workout.deleteWorkout', { id });
    await h.do('workout.updateWorkoutTimes', { id, change: { activeMs: 60_000 } }, { expectError: true });
    await calendar(h);
    await h.do('views.logsOf', { programId: pid });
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
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    h.at('2026-03-08T03:30');
    const spring = (await finish(h))!;
    const springStep = h.step;
    for (const s of ['2026-03-08T01:59', '2026-03-08T02:30', '2026-03-08T03:00', '2026-11-01T00:59', '2026-11-01T01:30', '2026-11-01T02:00']) {
      await h.do('workoutTimes.fromLocalInput', { value: s });
    }
    await h.do('workoutTimes.fromLocalInput', { value: 'not a time' });
    await h.do('workoutTimes.toLocalInput', { t: spring.startedAt });
    await h.do('workoutTimes.toLocalInput', { t: spring.endedAt });
    const start = h.ms('2026-03-08T01:00');
    await h.do('workoutTimes.retime', { w: h.ref(springStep), change: { startedAt: start } });
    await h.do('workout.updateWorkoutTimes', { id: spring.id, change: { startedAt: start } });
    await h.do('workoutTimes.timesProblem', { t: { startedAt: 10, endedAt: 5, activeMs: 0 }, at: 20 });
    await h.do('workoutTimes.timesProblem', { t: { startedAt: 0, endedAt: 8 * 86_400_000, activeMs: 8 * 86_400_000 }, at: 9 * 86_400_000 });

    h.at('2026-11-01T00:50');
    await h.do('workout.startWorkout', { programId: pid, dayId: lower, week: 1 });
    // 01:20 after the clocks went back: an hour and a half later.
    h.atMs(h.ms('2026-11-01T00:50') + 90 * 60_000);
    await finish(h);
    for (const t of ['2026-03-07T23:59', '2026-03-08T00:00', '2026-11-01T23:59']) await h.do('calendar.dayKey', { t: h.ms(t) }, { note: `local ${t}` });
    for (const t of ['2026-03-10T12:00', '2026-11-03T12:00']) await h.do('stats.weekStart', { t: h.ms(t) }, { note: `local ${t}` });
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
    const day1 = await h.do<ID>('oneOff.startOneOff', { input: { name: 'hotel gym' } });
    const goblet: ExerciseInput = { name: 'goblet squat', metric: 'weight_reps', repRange: '10-12', defaultSets: 2, startWeight: 16, progression: { type: 'none', increment: 0, unit: 'kg' }, restSeconds: 75 };
    const press: ExerciseInput = { name: 'dumbbell shoulder press', metric: 'weight_reps', repRange: '8-10', defaultSets: 2, startWeight: 12.5, progression: { type: 'none', increment: 0, unit: 'kg' }, restSeconds: 90 };
    const g = await h.do<ID>('repo.addExercise', { dayId: day1, input: goblet });
    const p = await h.do<ID>('repo.addExercise', { dayId: day1, input: press });
    await h.do('repo.setSupersetWithNext', { exerciseId: g, link: true });
    await log(h, planIdFor(g, 1, 1), { weight: 16, reps: 12 });
    await log(h, planIdFor(p, 1, 1), { weight: 12.5, reps: 10 });
    await log(h, planIdFor(g, 1, 2), { weight: 17.5, reps: 10 });
    await log(h, planIdFor(p, 1, 2), { weight: 13.75, reps: 8 });
    h.at('2026-01-20T06:50');
    await finish(h);
    h.at('2026-01-22T06:00');
    await h.do('oneOff.pastOneOffs');
    const day2 = await h.do<ID>('oneOff.startOneOff', { input: { name: '  ', from: day1 } });
    await view(h, ONE_OFFS_ID, day2, ONE_OFF_WEEK);
    const g2 = (await db.exercises.where('dayId').equals(day2).sortBy('order'))[0]!.id as ID;
    await log(h, planIdFor(g2, 1, 1), { weight: 17.5, reps: 12 });
    h.at('2026-01-22T06:20');
    await finish(h, 'early: open sets are skipped');
    await h.do('oneOff.pastOneOffs');
    await calendar(h);
  },
};

export const WORKOUT_CASES: CaseDef[] = [w2, w3, w4, dst, oneOff];
