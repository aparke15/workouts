import { db } from '../../../src/db/db';
import { dateKey, deleteBodyEntry, deleteTimer, logBody, saveTimer, updateAccountSettings } from '../../../src/db/account';
import { setCheckIn } from '../../../src/db/checkIns';
import { earlierNote, setExerciseNote, setNoteReply } from '../../../src/db/notes';
import {
  addDay,
  addExercise,
  archiveExercise,
  clearLog,
  createProgram,
  deleteDay,
  deleteProgram,
  lastWeightFor,
  listRecentlyDeleted,
  mustLoad,
  programHasTraining,
  restoreProgram,
  type ExerciseInput,
} from '../../../src/db/repo';
import { loadStatsInput, logSetWithOutcome } from '../../../src/db/stats';
import { undoable } from '../../../src/db/undo';
import { deleteWorkout, finishWorkout, startWorkout } from '../../../src/db/workout';
import { BACKUP_FORMAT, BACKUP_VERSION } from '../../../src/domain/backup';
import { checkInIdFor, exerciseNoteIdFor, noteReplyIdFor, planIdFor } from '../../../src/domain/ids';
import {
  ACCOUNT_KINDS,
  ALL_KINDS,
  CLIENT_WRITABLE,
  KINDS,
  RECORD_KINDS,
  STRUCTURE_KINDS,
  TRAINED_KINDS,
  TRAINER_UNWRITABLE,
  programOf,
  refsOf,
  slotIdOf,
  type AccountKind,
  type Kind,
  type RecordKind,
} from '../../../src/domain/kinds';
import { ONE_OFFS_ID } from '../../../src/domain/oneOff';
import { guessPerSide, perSideOf } from '../../../src/domain/perSide';
import { usesBar } from '../../../src/domain/plates';
import { EXPORTED_KINDS, EXPORT_FORMAT, EXPORT_VERSION, NOT_EXPORTED } from '../../../src/domain/programImport';
import { allowedLastSet, allowedTypes, dropWeight, lastSetFor, typeOf } from '../../../src/domain/setTypes';
import { buildHistories, weekStart, weeklySummary } from '../../../src/domain/stats';
import type { BaseRecord, Metric } from '../../../src/domain/types';
import { LIMITS, isValidAccountRecord, isValidRecord } from '../../../src/domain/validate';
import type { CaseDef, Harness } from '../harness';
import { dayNamed, dayView, exerciseNamed, logsOf } from '../views';
import { log, parityProgram } from './program';
import { calendar } from './workout';

const isAccount = (k: Kind): k is AccountKind => (ACCOUNT_KINDS as readonly Kind[]).includes(k);
const validate = (k: Kind, row: unknown) => (isAccount(k) ? isValidAccountRecord(k, row) : isValidRecord(k as RecordKind, row));

/** Checks every stored row of every kind with the validator a synced or restored row goes through. */
const validateAll = (h: Harness) =>
  h.query('validate.isValidRecord/isValidAccountRecord', { rows: 'every stored row' }, async () => {
    const out: Record<string, { rows: number; valid: number }> = {};
    for (const k of ALL_KINDS) {
      const rows = (await db.recordTable(k).toArray()).map(({ dirty: _d, ...r }) => r);
      out[k] = { rows: rows.length, valid: rows.filter((r) => validate(k, r)).length };
    }
    return out;
  });

const registry: CaseDef = {
  name: 'registry-kinds-and-slot-ids',
  title: 'The record-kind registry (src/domain/kinds.ts), program export kinds and deterministic slot ids',
  journeys: ['B4', 'S1'],
  zone: 'UTC',
  start: '2026-12-01T00:00',
  async run(h) {
    await h.check('kinds.KINDS', {}, () => ({
      ALL_KINDS,
      RECORD_KINDS,
      ACCOUNT_KINDS,
      CLIENT_WRITABLE,
      TRAINER_UNWRITABLE,
      STRUCTURE_KINDS,
      TRAINED_KINDS,
      kinds: Object.fromEntries(
        ALL_KINDS.map((k) => {
          const d = KINDS[k] as { set: string; role?: string; clientWritable: boolean; trainerWritable?: false; noun: string };
          return [k, { set: d.set, role: d.role, clientWritable: d.clientWritable, trainerWritable: d.trainerWritable ?? true, noun: d.noun, refs: d.set === 'space' ? refsOf(k as RecordKind) : undefined, slotId: d.set === 'space' ? slotIdOf(k as RecordKind) !== undefined : false }];
        }),
      ),
    }));
    await h.check('programImport.EXPORTED_KINDS', {}, () => ({ EXPORT_FORMAT, EXPORT_VERSION, EXPORTED_KINDS, NOT_EXPORTED }));
    await h.check('backup.BACKUP_FORMAT', {}, () => ({ BACKUP_FORMAT, BACKUP_VERSION }));
    await h.check('validate.LIMITS', {}, () => LIMITS);
    await h.check('db.verno', {}, () => db.verno);
    await h.check('oneOff.ONE_OFFS_ID', {}, () => ONE_OFFS_ID);
    await h.check('ids.planIdFor', { exerciseId: 'ex-1', week: 3, setNumber: 12 }, () => planIdFor('ex-1', 3, 12));
    await h.check('ids.exerciseNoteIdFor', { exerciseId: 'ex-1', week: 3 }, () => exerciseNoteIdFor('ex-1', 3));
    await h.check('ids.noteReplyIdFor', { exerciseId: 'ex-1', week: 3 }, () => noteReplyIdFor('ex-1', 3));
    await h.check('ids.checkInIdFor', { weekStart: '2026-11-29' }, () => checkInIdFor('2026-11-29'));
    const samples: Record<string, Record<string, unknown>> = {
      setPlans: { id: 'x', updatedAt: 1, exerciseId: 'ex-9', week: 2, setNumber: 4, programId: 'p' },
      exerciseNotes: { id: 'x', updatedAt: 1, exerciseId: 'ex-9', week: 2, programId: 'p' },
      noteReplies: { id: 'x', updatedAt: 1, exerciseId: 'ex-9', week: 2, programId: 'p' },
    };
    for (const k of RECORD_KINDS) {
      const slot = slotIdOf(k);
      if (slot) await h.check('kinds.slotIdOf', { kind: k, row: samples[k] }, () => slot(samples[k] as unknown as BaseRecord));
    }
    await h.check('kinds.programOf', { kind: 'programs', row: { id: 'p-1' } }, () => programOf('programs', { id: 'p-1', updatedAt: 1 } as unknown as BaseRecord));
    await h.check('kinds.programOf', { kind: 'setLogs', row: { id: 'l-1', programId: 'p-2' } }, () => programOf('setLogs', { id: 'l-1', updatedAt: 1, programId: 'p-2' } as unknown as BaseRecord));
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
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    await h.command('notes.setExerciseNote', { exerciseId: bench, week: 1, text: '  felt strong  ' }, () => setExerciseNote(bench, 1, '  felt strong  '));
    await h.command('notes.setNoteReply', { exerciseId: bench, week: 1, text: 'nice, add a rep next week' }, () => setNoteReply(bench, 1, 'nice, add a rep next week'));
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: (w) => w && { id: w.id, activeMs: w.activeMs } });
    await h.query('notes.earlierNote', { exerciseId: bench, week: 2 }, () => earlierNote(bench, 2));
    const today = dateKey();
    await h.command('account.logBody', { input: { date: today, weight: 81.35, bodyFat: 18.5, unit: 'kg' } }, () => logBody({ date: today, weight: 81.35, bodyFat: 18.5, unit: 'kg' }));
    const settings = { unit: 'kg' as const, mark: { kind: 'emoji' as const, emoji: '🔥' }, countdown: 3 as const, plates: { kg: { bar: 15, plates: [20, 10, 5, 2.5, 1.25, 0.5] } } };
    await h.command('account.updateAccountSettings', { patch: settings }, () => updateAccountSettings(settings));
    const timer = { blocks: [{ kind: 'tabata' as const, work: 20, rest: 10, rounds: 8 }, { kind: 'rest' as const, time: 60 }], repeat: 2, restBetween: 30 };
    await h.command('account.saveTimer', { name: ' finisher ', timer }, () => saveTimer(' finisher ', timer));
    const week = dateKey(weekStart(h.clock));
    await h.command('checkIns.setCheckIn', { weekStart: week, values: { sleep: 4, soreness: 2, energy: 5, text: ' good week ' } }, () => setCheckIn(week, { sleep: 4, soreness: 2, energy: 5, text: ' good week ' }));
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
  notes: ['Each check names the change made to the kind’s valid base row and the validator’s answer. `expectedValid` is what the case author meant; the generator fails if the answer differs, so a change in a rule shows as a failure, not drift.'],
  async run(h) {
    for (const k of ALL_KINDS) {
      const base = BASE[k];
      for (const [what, change, ok] of COMMON) {
        const row = change(base);
        const valid = await h.check(isAccount(k) ? 'validate.isValidAccountRecord' : 'validate.isValidRecord', { kind: k, change: what, row }, () => validate(k, row));
        if (valid !== ok) throw new Error(`malformed-records: ${k} "${what}" was ${valid}, meant ${ok}`);
      }
      for (const [what, patch, ok] of SPECIFIC[k] ?? []) {
        const row = { ...base, ...patch };
        const valid = await h.check(isAccount(k) ? 'validate.isValidAccountRecord' : 'validate.isValidRecord', { kind: k, change: what, row }, () => validate(k, row));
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
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 10 });
    await log(h, planIdFor(bench, 1, 2), { weight: 22.5, reps: 9 });
    await h.command('notes.setExerciseNote', { exerciseId: bench, week: 1, text: 'shoulder ok' }, () => setExerciseNote(bench, 1, 'shoulder ok'));
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: (w) => w?.id });
    await h.command('account.logBody', { input: { date: '2026-05-04', weight: 79.9, unit: 'kg' } }, () => logBody({ date: '2026-05-04', weight: 79.9, unit: 'kg' }));
    await h.command('account.logBody', { input: { date: '2026-05-03', weight: 80.2, unit: 'kg' } }, () => logBody({ date: '2026-05-03', weight: 80.2, unit: 'kg' }));
    const timer = { blocks: [{ kind: 'amrap' as const, time: 600 }], repeat: 1, restBetween: 0 };
    await h.command('account.saveTimer', { name: 'amrap 10', timer }, () => saveTimer('amrap 10', timer));
    await h.command('checkIns.setCheckIn', { weekStart: '2026-05-03', values: { energy: 3 } }, () => setCheckIn('2026-05-03', { energy: 3 }));
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    const row = await exerciseNamed(upper, 'cable row');
    await h.query('repo.programHasTraining', { id: pid }, () => programHasTraining(pid));
    await h.command('repo.deleteProgram', { id: pid }, () => deleteProgram(pid));
    await h.query('repo.listRecentlyDeleted', {}, async () => (await listRecentlyDeleted()).map((p) => p.id));
    await h.query('repo.listRecentlyDeleted', { at: '31 days later' }, async () => (await listRecentlyDeleted(h.clock + 31 * 86_400_000)).map((p) => p.id));
    await h.command('repo.restoreProgram', { id: pid }, () => restoreProgram(pid));
    await h.command('repo.clearLog', { planId: planIdFor(bench, 1, 2) }, () => clearLog(planIdFor(bench, 1, 2)));
    await h.command('notes.setExerciseNote', { exerciseId: bench, week: 1, text: '   ' }, () => setExerciseNote(bench, 1, '   '));
    await h.command('repo.archiveExercise', { id: row }, () => archiveExercise(row));
    await h.command('repo.deleteDay', { id: lower }, () => deleteDay(lower));
    const w = (await db.workouts.toArray())[0]!.id;
    await h.command('workout.deleteWorkout', { id: w }, () => deleteWorkout(w));
    await h.command('account.logBody', { input: { date: '2026-05-04', unit: 'kg' } }, () => logBody({ date: '2026-05-04', unit: 'kg' }));
    await h.command('account.deleteBodyEntry', { id: 'w-2026-05-03' }, () => deleteBodyEntry('w-2026-05-03'));
    const t = (await db.timers.toArray())[0]!.id;
    await h.command('account.deleteTimer', { id: t }, () => deleteTimer(t));
    await h.command('checkIns.setCheckIn', { weekStart: '2026-05-03', values: {} }, () => setCheckIn('2026-05-03', {}));
    const made = await h.command('undo.undoable(repo.addDay)', { programId: pid, name: 'extra', type: 'cardio' }, () => undoable(() => addDay(pid, 'extra', 'cardio')), { view: (u) => u.value });
    await h.command('undo.undo', { of: 'the previous undoable(repo.addDay)' }, () => made.undo());
    await h.command('undo.undo', { of: 'the same undo again (does nothing)' }, () => made.undo());
    await h.query('views.logsOf', { programId: pid }, () => logsOf(pid));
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
      ['bulgarian split squat', 'weight_reps'],
      ['jump lunge', 'time'],
      ['side plank', 'time'],
      ['barbell back squat', 'weight_reps'],
      ['kettlebell swings', 'weight_reps'],
      ['concentration curl', 'weight_reps'],
      ['cable row', 'weight_reps'],
      ['', 'weight_reps'],
    ];
    for (const [name, metric] of names) await h.check('perSide.guessPerSide', { name, metric }, () => guessPerSide(name, metric));
    const pid = await h.command('repo.createProgram', { name: 'sides', weeks: 1, isTemplate: false }, () => createProgram({ name: 'sides', weeks: 1, isTemplate: false }));
    const day = await h.command('repo.addDay', { programId: pid, name: 'day', type: 'strength' }, () => addDay(pid, 'day', 'strength'));
    const kg = { type: 'none' as const, increment: 0, unit: 'kg' as const };
    const inputs: ExerciseInput[] = [
      { name: 'dumbbell bench press', metric: 'weight_reps', repRange: '8-12', defaultSets: 2, startWeight: 17.5, progression: kg, restSeconds: 90 },
      { name: 'bulgarian split squat', metric: 'weight_reps', repRange: '8-10', defaultSets: 2, startWeight: 12.5, progression: kg, restSeconds: 90, perSide: { weight: true, amount: true } },
      { name: 'dumbbell row', metric: 'weight_reps', repRange: '10', defaultSets: 1, startWeight: 30, progression: kg, restSeconds: 60, perSide: {} },
      { name: 'side plank', metric: 'time', repRange: '30s', defaultSets: 1, progression: kg, restSeconds: 30 },
      { name: 'barbell back squat', metric: 'weight_reps', repRange: '5', defaultSets: 1, startWeight: 100, progression: kg, restSeconds: 180 },
    ];
    const ids: string[] = [];
    for (const input of inputs) ids.push(await h.command('repo.addExercise', { dayId: day, input }, () => addExercise(day, input)));
    await h.query('views.dayView', { programId: pid, dayId: day, week: 1 }, () => dayView(pid, day, 1));
    for (const id of ids) {
      await h.query('plates.usesBar', { exerciseId: id }, async () => {
        const e = (await db.exercises.get(id))!;
        return { usesBar: usesBar(e), perSide: perSideOf(e) };
      });
    }
    await log(h, planIdFor(ids[0]!, 1, 1), { weight: 17.5, reps: 12 });
    await log(h, planIdFor(ids[1]!, 1, 1), { weight: 12.5, reps: 10 });
    await log(h, planIdFor(ids[3]!, 1, 1), { time: 32.5 });
    await h.query('stats.buildHistories', { from: 'db/stats.ts loadStatsInput' }, async () => buildHistories(await loadStatsInput()));
    await h.query('stats.weeklySummary', { count: 1 }, async () => weeklySummary(await loadStatsInput(), 1, h.clock));
  },
};

const setTypes: CaseDef = {
  name: 'set-types',
  title: 'Set types: planned last sets (amrap, drop), warm-ups and drops left out of goals, records and the calendar; a logged amrap set changed back to normal',
  journeys: ['set-types', 'log-workout', 'history'],
  zone: 'Europe/Paris',
  start: '2026-06-15T18:00',
  async run(h) {
    for (const m of ['weight_reps', 'reps_only', 'time', 'interval'] as Metric[]) {
      await h.check('setTypes.allowedTypes', { metric: m }, () => allowedTypes(m));
      await h.check('setTypes.allowedLastSet', { metric: m }, () => allowedLastSet(m));
    }
    await h.check('setTypes.lastSetFor', { metric: 'time', lastSet: 'amrap' }, () => lastSetFor('time', 'amrap'));
    const pid = await h.command('repo.createProgram', { name: 'types', weeks: 2, isTemplate: false }, () => createProgram({ name: 'types', weeks: 2, isTemplate: false }));
    const day = await h.command('repo.addDay', { programId: pid, name: 'legs', type: 'strength' }, () => addDay(pid, 'legs', 'strength'));
    const squatIn: ExerciseInput = { name: 'barbell back squat', metric: 'weight_reps', repRange: '5-8', defaultSets: 3, startWeight: 82.5, progression: { type: 'double_progression', increment: 2.5, unit: 'kg' }, restSeconds: 180, lastSet: 'amrap' };
    const pressIn: ExerciseInput = { name: 'leg press', metric: 'weight_reps', repRange: '10-12', defaultSets: 3, startWeight: 140, progression: { type: 'double_progression', increment: 5, unit: 'kg' }, restSeconds: 90, lastSet: 'drop' };
    const squat = await h.command('repo.addExercise', { dayId: day, input: squatIn }, () => addExercise(day, squatIn));
    const press = await h.command('repo.addExercise', { dayId: day, input: pressIn }, () => addExercise(day, pressIn));
    await h.query('views.dayView', { programId: pid, dayId: day, week: 1 }, () => dayView(pid, day, 1));
    // A warm-up-only day before: logged, but not training on the calendar.
    h.at('2026-06-14T09:00');
    const warm = planIdFor(squat, 1, 1);
    await h.command('stats.logSetWithOutcome', { planId: warm, actual: { weight: 60, reps: 5, type: 'warmup' } }, () => logSetWithOutcome(warm, { weight: 60, reps: 5, type: 'warmup' }));
    await calendar(h);
    h.at('2026-06-15T18:30');
    const s2 = planIdFor(squat, 1, 2);
    const s3 = planIdFor(squat, 1, 3);
    await h.command('stats.logSetWithOutcome', { planId: s2, actual: { weight: 82.5, reps: 8 } }, () => logSetWithOutcome(s2, { weight: 82.5, reps: 8 }));
    await h.command('stats.logSetWithOutcome', { planId: s3, actual: { weight: 82.5, reps: 11, type: 'amrap' } }, () => logSetWithOutcome(s3, { weight: 82.5, reps: 11, type: 'amrap' }));
    for (const s of [1, 2]) await log(h, planIdFor(press, 1, s), { weight: 140, reps: 12 });
    await h.check('setTypes.dropWeight', { from: 140, progression: pressIn.progression }, () => dropWeight(140, pressIn));
    await h.check('setTypes.dropWeight', { from: 22.5, progression: { type: 'none', increment: 0, unit: 'kg' } }, () => dropWeight(22.5, { progression: { type: 'none', increment: 0, unit: 'kg' } }));
    await log(h, planIdFor(press, 1, 3), { weight: 112.5, reps: 15, type: 'drop' });
    await h.query('repo.lastWeightFor', { exerciseId: press }, async () => lastWeightFor(await mustLoad(pid), press));
    await h.query('repo.lastWeightFor', { exerciseId: squat }, async () => lastWeightFor(await mustLoad(pid), squat));
    await h.query('setTypes.typeOf', { planId: s3 }, async () => {
      const full = await mustLoad(pid);
      const ex = full.exercises.find((e) => e.id === squat)!;
      const plans = full.plans.filter((p) => p.exerciseId === squat && p.week === 1);
      return plans.sort((a, b) => a.setNumber - b.setNumber).map((p) => typeOf(ex, p, plans, full.logs.find((l) => l.setPlanId === p.id)));
    });
    await h.query('views.dayView', { programId: pid, dayId: day, week: 1 }, () => dayView(pid, day, 1));
    await h.query('views.dayView', { programId: pid, dayId: day, week: 2 }, () => dayView(pid, day, 2));
    await log(h, s3, { weight: 82.5, reps: 11 });
    await h.query('views.logsOf', { programId: pid }, () => logsOf(pid));
    await calendar(h);
  },
};

export const RECORD_CASES: CaseDef[] = [registry, everyKind, malformed, tombstones, perSide, setTypes];
