import { db } from '../../../src/db/db';
import type { ExerciseInput } from '../../../src/db/repo';
import { dateKey } from '../../../src/db/account';
import { planIdFor } from '../../../src/domain/ids';
import { ACCOUNT_KINDS, ALL_KINDS, RECORD_KINDS, slotIdOf, type AccountKind, type Kind } from '../../../src/domain/kinds';
import { weekStart } from '../../../src/domain/stats';
import type { ID, Metric } from '../../../src/domain/types';
import type { CaseDef, Harness } from '../harness';
import { dayNamed, exerciseNamed } from '../views';
import { log, parityProgram } from './program';
import { calendar } from './workout';

const isAccount = (k: Kind): k is AccountKind => (ACCOUNT_KINDS as readonly Kind[]).includes(k);

/** Checks every stored row of every kind with the validator a synced or restored row goes through. */
const validateAll = (h: Harness) => h.do('views.validateStoredRows');

const registry: CaseDef = {
  name: 'registry-kinds-and-slot-ids',
  title: 'The record-kind registry (src/domain/kinds.ts), program export kinds and deterministic slot ids',
  journeys: ['B4', 'S1'],
  zone: 'UTC',
  start: '2026-12-01T00:00',
  async run(h) {
    await h.do('kinds.descriptor');
    await h.do('programImport.exportKinds');
    await h.do('backup.formats');
    await h.do('validate.LIMITS');
    await h.do('db.verno');
    await h.do('oneOff.ONE_OFFS_ID');
    await h.do('ids.planIdFor', { exerciseId: 'ex-1', week: 3, setNumber: 12 });
    await h.do('ids.exerciseNoteIdFor', { exerciseId: 'ex-1', week: 3 });
    await h.do('ids.noteReplyIdFor', { exerciseId: 'ex-1', week: 3 });
    await h.do('ids.checkInIdFor', { weekStart: '2026-11-29' });
    const samples: Record<string, Record<string, unknown>> = {
      setPlans: { id: 'x', updatedAt: 1, exerciseId: 'ex-9', week: 2, setNumber: 4, programId: 'p' },
      exerciseNotes: { id: 'x', updatedAt: 1, exerciseId: 'ex-9', week: 2, programId: 'p' },
      noteReplies: { id: 'x', updatedAt: 1, exerciseId: 'ex-9', week: 2, programId: 'p' },
    };
    for (const k of RECORD_KINDS) if (slotIdOf(k)) await h.do('kinds.slotIdOf', { kind: k, row: samples[k]! });
    await h.do('kinds.programOf', { kind: 'programs', row: { id: 'p-1', updatedAt: 1 } });
    await h.do('kinds.programOf', { kind: 'setLogs', row: { id: 'l-1', updatedAt: 1, programId: 'p-2' } });
  },
};

const everyKind: CaseDef = {
  name: 'every-kind-written-by-the-app',
  title: 'One case that writes every record kind through the app’s own functions; every stored row passes the validator',
  journeys: ['W1', 'notes', 'body', 'timers', 'B1'],
  zone: 'Pacific/Auckland',
  start: '2026-12-01T07:00',
  notes: ['A body entry is keyed by its local date (w-YYYY-MM-DD) and a check-in by its week start (checkin-YYYY-MM-DD): both deterministic ids.'],
  async run(h) {
    const { pid, upper } = await parityProgram(h, 'every kind');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    await h.do('notes.setExerciseNote', { exerciseId: bench, week: 1, text: '  felt strong  ' });
    await h.do('notes.setNoteReply', { exerciseId: bench, week: 1, text: 'nice, add a rep next week' });
    await h.do('workout.finishWorkout');
    await h.do('notes.earlierNote', { exerciseId: bench, week: 2 });
    await h.do('account.dateKey', (at) => ({ t: at }), { note: 'the local date a weigh-in made now is keyed by' });
    await h.do('account.logBody', (at) => ({ input: { date: dateKey(at), weight: 81.35, bodyFat: 18.5, unit: 'kg' } }), { note: 'date: the local date of the step’s clock' });
    await h.do('account.updateAccountSettings', { patch: { unit: 'kg', mark: { kind: 'emoji', emoji: '🔥' }, countdown: 3, plates: { kg: { bar: 15, plates: [20, 10, 5, 2.5, 1.25, 0.5] } } } });
    await h.do('account.saveTimer', { name: ' finisher ', timer: { blocks: [{ kind: 'tabata', work: 20, rest: 10, rounds: 8 }, { kind: 'rest', time: 60 }], repeat: 2, restBetween: 30 } });
    await h.do('checkIns.setCheckIn', (at) => ({ weekStart: dateKey(weekStart(at)), values: { sleep: 4, soreness: 2, energy: 5, text: ' good week ' } }), { note: 'weekStart: the local week start of the step’s clock' });
    await validateAll(h);
  },
};

/** A valid row of each kind, for the malformed-row checks. */
const BASE: Record<Kind, Record<string, unknown>> = {
  programs: { id: 'p-1', createdAt: 1, updatedAt: 2, name: 'block', weeks: 4, notes: '', isTemplate: false },
  days: { id: 'd-1', updatedAt: 2, programId: 'p-1', name: 'upper', order: 0, type: 'strength' },
  exercises: {
    id: 'e-1',
    updatedAt: 2,
    programId: 'p-1',
    dayId: 'd-1',
    name: 'bench',
    order: 0,
    metric: 'weight_reps',
    repRange: '8-12',
    defaultSets: 3,
    startWeight: 22.5,
    progression: { type: 'double_progression', increment: 2.5, unit: 'kg' },
    restSeconds: 90,
    weekSetCounts: { '2': 4, '10': 2 },
    activeFromWeek: 1,
  },
  setPlans: { id: 'e-1:w1:s1', updatedAt: 2, programId: 'p-1', exerciseId: 'e-1', week: 1, setNumber: 1, goalWeight: 22.5, goalReps: 8 },
  setLogs: { id: 'l-1', updatedAt: 2, programId: 'p-1', exerciseId: 'e-1', setPlanId: 'e-1:w1:s1', week: 1, date: 1_764_547_200_000, done: true, actualWeight: 22.5, actualReps: 9 },
  exerciseNotes: { id: 'e-1:w1:note', updatedAt: 2, programId: 'p-1', exerciseId: 'e-1', week: 1, text: 'note' },
  noteReplies: { id: 'e-1:w1:reply', updatedAt: 2, programId: 'p-1', exerciseId: 'e-1', week: 1, text: 'reply' },
  workouts: { id: 'w-1', updatedAt: 2, programId: 'p-1', dayId: 'd-1', week: 1, startedAt: 1000, endedAt: 481_000, activeMs: 480_000 },
  programStates: { id: 'p-1', updatedAt: 2, programId: 'p-1', status: 'active' },
  bodyEntries: { id: 'w-2026-12-01', updatedAt: 2, date: '2026-12-01', unit: 'kg', weight: 80.5 },
  accountSettings: { id: 'settings', updatedAt: 2, unit: 'kg' },
  timers: { id: 't-1', updatedAt: 2, name: 'emom', timer: { blocks: [{ kind: 'emom', every: 60, rounds: 10 }], repeat: 1, restBetween: 0 } },
  checkIns: { id: 'checkin-2026-11-29', updatedAt: 2, weekStart: '2026-11-29', sleep: 4 },
};

/** Changes that break (or, marked ok, don't break) a row of every kind. */
const COMMON: [string, (r: Record<string, unknown>) => unknown, boolean][] = [
  ['valid as is', (r) => r, true],
  ['an unknown extra field is kept and allowed', (r) => ({ ...r, extra: { nested: [1, 2] } }), true],
  ['no id', ({ id: _id, ...r }) => r, false],
  ['empty id', (r) => ({ ...r, id: '' }), false],
  ['id of 101 characters', (r) => ({ ...r, id: 'x'.repeat(101) }), false],
  ['id of 100 characters', (r) => ({ ...r, id: 'x'.repeat(100) }), true],
  ['numeric id', (r) => ({ ...r, id: 7 }), false],
  ['no updatedAt', ({ updatedAt: _u, ...r }) => r, false],
  ['negative updatedAt', (r) => ({ ...r, updatedAt: -1 }), false],
  ['updatedAt as a string', (r) => ({ ...r, updatedAt: '2' }), false],
  ['createdAt as a string', (r) => ({ ...r, createdAt: '1' }), false],
  ['createdAt null', (r) => ({ ...r, createdAt: null }), true],
  ['deletion marker with only id and times', (r) => ({ id: r['id'], updatedAt: 3, deletedAt: 3 }), true],
  ['deletion marker with a string deletedAt', (r) => ({ ...r, deletedAt: 'yes' }), false],
  ['deletedAt null is a live row (checked in full)', (r) => ({ ...r, deletedAt: null }), true],
  ['not an object (an array)', (r) => [r], false],
  ['null', () => null, false],
];

const SPECIFIC: Partial<Record<Kind, [string, Record<string, unknown>, boolean][]>> = {
  programs: [
    ['0 weeks', { weeks: 0 }, false],
    ['105 weeks', { weeks: 105 }, false],
    ['2.5 weeks', { weeks: 2.5 }, false],
    ['name of 201 characters', { name: 'n'.repeat(201) }, false],
    ['isTemplate missing', { isTemplate: undefined }, false],
    ['type yoga', { type: 'yoga' }, false],
    ['type mobility', { type: 'mobility' }, true],
    ['11 tags', { tags: Array.from({ length: 11 }, (_, i) => `t${i}`) }, false],
    ['an empty tag', { tags: [''] }, false],
  ],
  days: [
    ['type rest', { type: 'rest' }, false],
    ['order as a fraction', { order: 1.5 }, true],
    ['no programId', { programId: undefined }, false],
  ],
  exercises: [
    ['interval metric without a timer', { metric: 'interval' }, false],
    ['a timer on a weight_reps exercise', { timer: { blocks: [{ kind: 'work', time: 30 }], repeat: 1, restBetween: 0 } }, false],
    ['51 default sets', { defaultSets: 51 }, false],
    ['rest of 3601 seconds', { restSeconds: 3601 }, false],
    ['week 0 in weekSetCounts', { weekSetCounts: { '0': 3 } }, false],
    ['51 sets in a week', { weekSetCounts: { '1': 51 } }, false],
    ['increment of 1000.5', { progression: { type: 'fixed_increment', increment: 1000.5, unit: 'kg' } }, false],
    ['progression unit stone', { progression: { type: 'none', increment: 0, unit: 'st' } }, false],
    ['bar unknown', { bar: 'safety' }, false],
    ['bar ez', { bar: 'ez' }, true],
    ['lastSet warmup', { lastSet: 'warmup' }, false],
    ['perSide weight not a boolean', { perSide: { weight: 'yes' } }, false],
    ['fractional start weight 0.25', { startWeight: 0.25 }, true],
    ['start weight above 100000', { startWeight: 100_000.5 }, false],
  ],
  setPlans: [
    ['set number 0', { setNumber: 0 }, false],
    ['set number 51', { setNumber: 51 }, false],
    ['negative goal weight', { goalWeight: -2.5 }, false],
    ['override without propagate', { override: { weight: 25 } }, false],
    ['override that propagates', { override: { weight: 25, propagate: true } }, true],
  ],
  setLogs: [
    ['negative date', { date: -1 }, false],
    ['done missing', { done: undefined }, false],
    ['type superset', { type: 'superset' }, false],
    ['type drop', { type: 'drop' }, true],
    ['note of 1001 characters', { note: 'n'.repeat(1001) }, false],
    ['fractional reps', { actualReps: 7.5 }, true],
  ],
  exerciseNotes: [
    ['text of 2001 characters', { text: 't'.repeat(2001) }, false],
    ['week 105', { week: 105 }, false],
  ],
  noteReplies: [['text missing', { text: undefined }, false]],
  workouts: [
    ['active time over a week', { activeMs: 7 * 86_400_000 + 1 }, false],
    ['negative start', { startedAt: -5 }, false],
  ],
  programStates: [
    ['status paused', { status: 'paused' }, false],
    ['status ended with endedAt', { status: 'ended', endedAt: 5 }, true],
  ],
  bodyEntries: [
    ['date 2026-1-1', { date: '2026-1-1' }, false],
    ['weight 0.5', { weight: 0.5 }, false],
    ['body fat 81', { bodyFat: 81 }, false],
    ['no weight and no body fat', { weight: undefined }, true],
  ],
  accountSettings: [
    ['countdown 4', { countdown: 4 }, false],
    ['two emoji as a mark', { mark: { kind: 'emoji', emoji: '🔥🔥' } }, false],
    ['color mark', { mark: { kind: 'color', color: 'teal' } }, true],
    ['plates for stone', { plates: { st: { bar: 1, plates: [1] } } }, false],
    ['theme unknown', { theme: 'neon' }, false],
  ],
  timers: [
    ['no blocks', { timer: { blocks: [], repeat: 1, restBetween: 0 } }, false],
    ['name missing', { name: undefined }, false],
  ],
  checkIns: [
    ['nothing in it', { sleep: undefined }, false],
    ['only blank text', { sleep: undefined, text: '   ' }, false],
    ['sleep 6', { sleep: 6 }, false],
    ['week start 2026-11-29T00:00', { weekStart: '2026-11-29T00:00' }, false],
  ],
};

const malformed: CaseDef = {
  name: 'malformed-records',
  title: 'The validator every synced, restored or imported row goes through (src/domain/validate.ts): common and per-kind malformed rows',
  journeys: ['B2', 'S2', 'refused'],
  zone: 'UTC',
  start: '2026-12-01T00:00',
  notes: [
    'Each check’s note names the change made to the kind’s valid base row; the result is the validator’s answer. The case author’s intended answer is kept in scripts/parity/cases/records.ts and the generator fails if the validator disagrees, so a change in a rule shows as a failure, not silent drift.',
    'A field set to undefined in the base row is absent in the row checked (JSON has no undefined).',
  ],
  async run(h) {
    for (const k of ALL_KINDS) {
      const base = BASE[k];
      const op = isAccount(k) ? 'validate.isValidAccountRecord' : 'validate.isValidRecord';
      const checks: [string, unknown, boolean][] = [...COMMON.map(([what, change, ok]) => [what, change(base), ok] as [string, unknown, boolean]), ...(SPECIFIC[k] ?? []).map(([what, patch, ok]) => [what, { ...base, ...patch }, ok] as [string, unknown, boolean])];
      for (const [what, row, ok] of checks) {
        const valid = await h.do<boolean>(op, { kind: k, row }, { note: what });
        if (valid !== ok) throw new Error(`malformed-records: ${k} "${what}" was ${valid}, meant ${ok}`);
      }
    }
  },
};

const tombstones: CaseDef = {
  name: 'tombstones-and-deletions',
  title: 'Deleting is a deletion marker (deletedAt), never an erase: programs, days, exercises, logs, notes, workouts and account records; undoing a create leaves a marker',
  journeys: ['delete-program', 'restore-program', 'W4', 'body', 'timers', 'notes'],
  zone: 'Europe/Madrid',
  start: '2026-05-04T08:00',
  async setup(h) {
    const { pid, upper } = await parityProgram(h, 'to delete');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 10 });
    await log(h, planIdFor(bench, 1, 2), { weight: 22.5, reps: 9 });
    await h.do('notes.setExerciseNote', { exerciseId: bench, week: 1, text: 'shoulder ok' });
    await h.do('workout.finishWorkout');
    await h.do('account.logBody', { input: { date: '2026-05-04', weight: 79.9, unit: 'kg' } });
    await h.do('account.logBody', { input: { date: '2026-05-03', weight: 80.2, unit: 'kg' } });
    await h.do('account.saveTimer', { name: 'amrap 10', timer: { blocks: [{ kind: 'amrap', time: 600 }], repeat: 1, restBetween: 0 } });
    await h.do('checkIns.setCheckIn', { weekStart: '2026-05-03', values: { energy: 3 } });
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    const row = await exerciseNamed(upper, 'cable row');
    await h.do('repo.programHasTraining', { id: pid });
    await h.do('repo.deleteProgram', { id: pid });
    await h.do('repo.listRecentlyDeleted');
    await h.do('repo.listRecentlyDeleted', (at) => ({ at: at + 31 * 86_400_000 }), { note: '31 days later' });
    await h.do('repo.restoreProgram', { id: pid });
    await h.do('repo.clearLog', { planId: planIdFor(bench, 1, 2) });
    await h.do('notes.setExerciseNote', { exerciseId: bench, week: 1, text: '   ' });
    await h.do('repo.archiveExercise', { id: row });
    await h.do('repo.deleteDay', { id: lower });
    await h.do('workout.deleteWorkout', { id: (await db.workouts.toArray())[0]!.id });
    await h.do('account.logBody', { input: { date: '2026-05-04', unit: 'kg' } });
    await h.do('account.deleteBodyEntry', { id: 'w-2026-05-03' });
    await h.do('account.deleteTimer', { id: (await db.timers.toArray())[0]!.id });
    await h.do('checkIns.setCheckIn', { weekStart: '2026-05-03', values: {} });
    await h.do('undo.undoable', { op: 'repo.addDay', args: { programId: pid, name: 'extra', type: 'cardio' } });
    const undoable = h.step;
    await h.do('undo.undo', { undoable });
    await h.do('undo.undo', { undoable }, { note: 'the same undo again: does nothing' });
    await h.do('views.logsOf', { programId: pid });
    await validateAll(h);
  },
};

const perSide: CaseDef = {
  name: 'per-side-sets',
  title: 'Per-side exercises: guessed from the name or chosen; weights logged per hand and reps per side; whether plates show',
  journeys: ['per-side', 'gym-floor', 'history'],
  zone: 'UTC',
  start: '2026-07-07T17:00',
  async run(h) {
    const names: [string, Metric][] = [
      ['dumbbell bench press', 'weight_reps'],
      ['walking lunge', 'weight_reps'],
      ['goblet squat', 'weight_reps'],
      ['single-arm dumbbell row', 'weight_reps'],
      ['dumbbell row', 'weight_reps'],
      ['bulgarian split squat', 'weight_reps'],
      ['jump lunge', 'time'],
      ['side plank', 'time'],
      ['barbell back squat', 'weight_reps'],
      ['kettlebell swings', 'weight_reps'],
      ['concentration curl', 'weight_reps'],
      ['cable row', 'weight_reps'],
      ['', 'weight_reps'],
    ];
    for (const [name, metric] of names) await h.do('perSide.guessPerSide', { name, metric });
    const pid = await h.do<ID>('repo.createProgram', { input: { name: 'sides', weeks: 1, isTemplate: false } });
    const day = await h.do<ID>('repo.addDay', { programId: pid, name: 'day', type: 'strength' });
    const kg = { type: 'none' as const, increment: 0, unit: 'kg' as const };
    const inputs: ExerciseInput[] = [
      { name: 'dumbbell bench press', metric: 'weight_reps', repRange: '8-12', defaultSets: 2, startWeight: 17.5, progression: kg, restSeconds: 90 },
      { name: 'bulgarian split squat', metric: 'weight_reps', repRange: '8-10', defaultSets: 2, startWeight: 12.5, progression: kg, restSeconds: 90, perSide: { weight: true, amount: true } },
      { name: 'dumbbell row', metric: 'weight_reps', repRange: '10', defaultSets: 1, startWeight: 30, progression: kg, restSeconds: 60, perSide: {} },
      { name: 'side plank', metric: 'time', repRange: '30s', defaultSets: 1, progression: kg, restSeconds: 30 },
      { name: 'barbell back squat', metric: 'weight_reps', repRange: '5', defaultSets: 1, startWeight: 100, progression: kg, restSeconds: 180 },
    ];
    const ids: ID[] = [];
    for (const input of inputs) ids.push(await h.do<ID>('repo.addExercise', { dayId: day, input }));
    await h.do('views.dayView', { programId: pid, dayId: day, week: 1 });
    for (const exerciseId of ids) await h.do('views.exercisePlates', { exerciseId });
    await log(h, planIdFor(ids[0]!, 1, 1), { weight: 17.5, reps: 12 });
    await log(h, planIdFor(ids[1]!, 1, 1), { weight: 12.5, reps: 10 });
    await log(h, planIdFor(ids[3]!, 1, 1), { time: 32.5 });
    await h.do('views.histories');
    await h.do('views.weeklySummary', (at) => ({ count: 1, now: at }));
  },
};

const setTypes: CaseDef = {
  name: 'set-types',
  title: 'Set types: planned last sets (amrap, drop), warm-ups and drops left out of goals, records and the calendar; a logged amrap set changed back to normal',
  journeys: ['set-types', 'log-workout', 'history'],
  zone: 'Europe/Paris',
  start: '2026-06-15T18:00',
  async run(h) {
    for (const metric of ['weight_reps', 'reps_only', 'time', 'interval'] as Metric[]) {
      await h.do('setTypes.allowedTypes', { metric });
      await h.do('setTypes.allowedLastSet', { metric });
    }
    await h.do('setTypes.lastSetFor', { metric: 'time', lastSet: 'amrap' });
    const pid = await h.do<ID>('repo.createProgram', { input: { name: 'types', weeks: 2, isTemplate: false } });
    const day = await h.do<ID>('repo.addDay', { programId: pid, name: 'legs', type: 'strength' });
    const squatIn: ExerciseInput = { name: 'barbell back squat', metric: 'weight_reps', repRange: '5-8', defaultSets: 3, startWeight: 82.5, progression: { type: 'double_progression', increment: 2.5, unit: 'kg' }, restSeconds: 180, lastSet: 'amrap' };
    const pressIn: ExerciseInput = { name: 'leg press', metric: 'weight_reps', repRange: '10-12', defaultSets: 3, startWeight: 140, progression: { type: 'double_progression', increment: 5, unit: 'kg' }, restSeconds: 90, lastSet: 'drop' };
    const squat = await h.do<ID>('repo.addExercise', { dayId: day, input: squatIn });
    const press = await h.do<ID>('repo.addExercise', { dayId: day, input: pressIn });
    await h.do('views.dayView', { programId: pid, dayId: day, week: 1 });
    // A warm-up-only day before: logged, but not training on the calendar.
    h.at('2026-06-14T09:00');
    await h.do('stats.logSetWithOutcome', { planId: planIdFor(squat, 1, 1), actual: { weight: 60, reps: 5, type: 'warmup' } });
    await calendar(h);
    h.at('2026-06-15T18:30');
    const s3 = planIdFor(squat, 1, 3);
    await h.do('stats.logSetWithOutcome', { planId: planIdFor(squat, 1, 2), actual: { weight: 82.5, reps: 8 } });
    await h.do('stats.logSetWithOutcome', { planId: s3, actual: { weight: 82.5, reps: 11, type: 'amrap' } });
    for (const s of [1, 2]) await log(h, planIdFor(press, 1, s), { weight: 140, reps: 12 });
    await h.do('setTypes.dropWeight', { from: 140, ex: { progression: pressIn.progression } });
    await h.do('setTypes.dropWeight', { from: 22.5, ex: { progression: { type: 'none', increment: 0, unit: 'kg' } } });
    await log(h, planIdFor(press, 1, 3), { weight: 112.5, reps: 15, type: 'drop' });
    await h.do('repo.lastWeightFor', { programId: pid, exerciseId: press });
    await h.do('repo.lastWeightFor', { programId: pid, exerciseId: squat });
    await h.do('views.typesOf', { programId: pid, exerciseId: squat, week: 1 });
    await h.do('views.dayView', { programId: pid, dayId: day, week: 1 });
    await h.do('views.dayView', { programId: pid, dayId: day, week: 2 });
    await log(h, s3, { weight: 82.5, reps: 11 });
    await h.do('views.logsOf', { programId: pid });
    await calendar(h);
  },
};

export const RECORD_CASES: CaseDef[] = [registry, everyKind, malformed, tombstones, perSide, setTypes];
