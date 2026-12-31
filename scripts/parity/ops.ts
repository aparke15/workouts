import { SHOWN_SPACE, db, setSetting, type AccountKind, type RecordKind } from '../../src/db/db';
import { dateKey, deleteBodyEntry, deleteTimer, logBody, saveTimer, updateAccountSettings } from '../../src/db/account';
import { applyRestore, firstDataAt, lastExportAt, localLookup, setLastExportAt } from '../../src/db/backup';
import { setCheckIn } from '../../src/db/checkIns';
import { exportProgram, importProgram, parseExport } from '../../src/db/io';
import { earlierNote, setExerciseNote, setNoteReply } from '../../src/db/notes';
import { pastOneOffs, startOneOff } from '../../src/db/oneOff';
import * as repo from '../../src/db/repo';
import { loadStatsInput, logSetWithOutcome } from '../../src/db/stats';
import { quickSwap, swap, unswap } from '../../src/db/swap';
import { createFromTemplate } from '../../src/db/templates';
import { undoable, type Undo } from '../../src/db/undo';
import * as workout from '../../src/db/workout';
import * as backup from '../../src/domain/backup';
import { dayKey, trainingByDay } from '../../src/domain/calendar';
import { checkInIdFor, exerciseNoteIdFor, noteReplyIdFor, planIdFor } from '../../src/domain/ids';
import { ACCOUNT_KINDS, ALL_KINDS, CLIENT_WRITABLE, KINDS, RECORD_KINDS, STRUCTURE_KINDS, TRAINED_KINDS, TRAINER_UNWRITABLE, programOf, refsOf, slotIdOf, type Kind } from '../../src/domain/kinds';
import { ONE_OFFS_ID } from '../../src/domain/oneOff';
import { guessPerSide, perSideOf } from '../../src/domain/perSide';
import { usesBar } from '../../src/domain/plates';
import { EXPORTED_KINDS, EXPORT_FORMAT, EXPORT_VERSION, NOT_EXPORTED } from '../../src/domain/programImport';
import { allowedLastSet, allowedTypes, dropWeight, lastSetFor, typeOf } from '../../src/domain/setTypes';
import { buildHistories, weekStart, weeklySummary } from '../../src/domain/stats';
import type { BaseRecord, ID } from '../../src/domain/types';
import { LIMITS, isValidAccountRecord, isValidRecord } from '../../src/domain/validate';
import { fromLocalInput, retime, timesProblem, toLocalInput } from '../../src/domain/workoutTimes';
import { phoneSnapshot, serverSnapshot } from '../../src/sync/backup';
import type { Remote, RemoteRow, SyncKind } from '../../src/sync/replicator';
import type { SpaceInfo } from '../../src/sync/status';
import { afterSetView, dayView, logsOf, programView, programsView } from './views';

/*
 * Every operation a parity case may run, by name: what it calls in src/, the shape of its
 * arguments and result, and whether the result is the function's own return value or a
 * projection of what it read. The generator and the replay test (replay.test.ts) both run steps
 * only through here, from the arguments as committed (canonical JSON, parsed back), so what a
 * fixture records is exactly what ran.
 */

/* eslint-disable @typescript-eslint/no-explicit-any */
type A = any;

export type OpType = 'command' | 'query' | 'check';

/** What a step can reach besides its arguments: earlier steps' recorded results (for $ref) and the undo functions undoable steps keep. */
export interface StepContext {
  results: Map<number, unknown>;
  undos: Map<number, Undo>;
}

export interface OpDef {
  type: OpType;
  /** The src/ function(s) it runs. */
  ref: string;
  /** The arguments, TypeScript-like. */
  args: string;
  /** The result, TypeScript-like. */
  result: string;
  /** Set when the result is not the function's own return value but built from it or from the database (see views.ts). */
  projection?: string;
  run: (args: A, ctx: StepContext, step: number) => unknown;
}

// ---------- decoding committed arguments ----------

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v);

/** Kind order: space kinds in push order, then account kinds (registry.descriptor.pushOrder, accountKinds). */
export const KIND_ORDER: readonly string[] = [...RECORD_KINDS, ...ACCOUNT_KINDS];

/**
 * An object keyed by record kind, with its keys in kind order (other keys after, sorted).
 * Canonical JSON sorts keys; the web walks these objects in insertion order, which for every
 * file it writes is kind order (domain/backup.ts buildBackup). So a committed one is read back
 * in kind order.
 */
export function kindOrdered<T>(o: T): T {
  if (!isObj(o)) return o;
  const keys = Object.keys(o);
  const known = KIND_ORDER.filter((k) => keys.includes(k));
  const rest = keys.filter((k) => !KIND_ORDER.includes(k)).sort();
  return Object.fromEntries([...known, ...rest].map((k) => [k, o[k]])) as T;
}

/** A backup file with each section's records and the account in kind order. */
export function fileOrdered<T>(raw: T): T {
  if (!isObj(raw)) return raw;
  const out: Record<string, unknown> = { ...raw };
  if (Array.isArray(raw['spaces'])) out['spaces'] = raw['spaces'].map((s) => (isObj(s) && isObj(s['records']) ? { ...s, records: kindOrdered(s['records']) } : s));
  if (isObj(raw['account'])) out['account'] = kindOrdered(raw['account']);
  return out as T;
}

/**
 * Replaces references in committed arguments:
 * `{"$ref": "step:N.result[.key|.index…]"}` is that step's recorded result (or part of it);
 * `"$without": [keys]` drops keys from it and `"$merge": {…}` sets keys on it (both shallow).
 */
export function resolveRefs(v: unknown, ctx: StepContext): unknown {
  if (Array.isArray(v)) return v.map((x) => resolveRefs(x, ctx));
  if (!isObj(v)) return v;
  if (typeof v['$ref'] === 'string') {
    const m = /^step:(\d+)\.result((?:\.[^.]+)*)$/.exec(v['$ref']);
    if (!m) throw new Error(`bad $ref ${v['$ref']}`);
    if (!ctx.results.has(Number(m[1]))) throw new Error(`$ref ${v['$ref']}: no such step yet`);
    let x: unknown = ctx.results.get(Number(m[1]));
    for (const key of m[2]!.split('.').slice(1)) {
      x = Array.isArray(x) ? x[Number(key)] : isObj(x) ? x[key] : undefined;
      if (x === undefined) throw new Error(`$ref ${v['$ref']}: nothing at ${key}`);
    }
    x = structuredClone(x);
    if (Array.isArray(v['$without']) && isObj(x)) for (const k of v['$without']) delete (x as Record<string, unknown>)[String(k)];
    if (isObj(v['$merge']) && isObj(x)) x = { ...x, ...(resolveRefs(v['$merge'], ctx) as object) };
    return x;
  }
  return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, resolveRefs(x, ctx)]));
}

/** An in-memory server for one record set: rows by rev, pulled in pages as src/sync/replicator.ts asks. */
function memoryRemote<K extends SyncKind>(rows: RemoteRow<K>[]): Remote<K> {
  return {
    push: () => Promise.reject(new Error('read-only fixture server')),
    pull: async (after, limit, kinds) => rows.filter((r) => r.rev > after && kinds.includes(r.kind)).sort((a, b) => a.rev - b.rev).slice(0, limit),
  };
}

const isAccount = (k: string): k is AccountKind => (ACCOUNT_KINDS as readonly string[]).includes(k);
const validate = (k: Kind, row: unknown) => (isAccount(k) ? isValidAccountRecord(k, row) : isValidRecord(k as RecordKind, row));

/** Runs a nested step's operation (for undo.undoable and fixture.failAfter). */
async function runNested(op: string, args: unknown, ctx: StepContext, step: number): Promise<unknown> {
  const def = OPS[op];
  if (!def) throw new Error(`unknown operation ${op}`);
  return def.run(args, ctx, step);
}

const cmd = (ref: string, args: string, result: string, run: OpDef['run']): OpDef => ({ type: 'command', ref, args, result, run });
const query = (ref: string, args: string, result: string, run: OpDef['run'], projection?: string): OpDef => ({ type: 'query', ref, args, result, run, projection });
const check = (ref: string, args: string, result: string, run: OpDef['run'], projection?: string): OpDef => ({ type: 'check', ref, args, result, run, projection });

const DB = 'src/db/';
const DOM = 'src/domain/';

export const OPS: Record<string, OpDef> = {
  // ---------- programs and goals (src/db/repo.ts) ----------
  'templates.createFromTemplate': cmd(`${DB}templates.ts createFromTemplate`, '{ template: BuiltinTemplate, name: string }', 'ID', (a) => createFromTemplate(a.template, a.name)),
  'repo.createProgram': cmd(`${DB}repo.ts createProgram`, '{ input: { name, weeks, isTemplate, notes?, draft?, type? } }', 'ID', (a) => repo.createProgram(a.input)),
  'repo.updateProgram': cmd(`${DB}repo.ts updateProgram`, '{ id: ID, patch: { name?, notes? } }', 'null', (a) => repo.updateProgram(a.id, a.patch)),
  'repo.addDay': cmd(`${DB}repo.ts addDay`, '{ programId: ID, name: string, type: DayType }', 'ID', (a) => repo.addDay(a.programId, a.name, a.type)),
  'repo.deleteDay': cmd(`${DB}repo.ts deleteDay`, '{ id: ID }', 'null', (a) => repo.deleteDay(a.id)),
  'repo.addExercise': cmd(`${DB}repo.ts addExercise`, '{ dayId: ID, input: ExerciseInput, weeks?: { from?, until? } }', 'ID', (a) => repo.addExercise(a.dayId, a.input, a.weeks)),
  'repo.updateExercise': cmd(`${DB}repo.ts updateExercise`, '{ id: ID, input: ExerciseInput }', 'null', (a) => repo.updateExercise(a.id, a.input)),
  'repo.archiveExercise': cmd(`${DB}repo.ts archiveExercise`, '{ id: ID }', 'null', (a) => repo.archiveExercise(a.id)),
  'repo.restoreExercise': cmd(`${DB}repo.ts restoreExercise`, '{ id: ID }', 'null', (a) => repo.restoreExercise(a.id)),
  'repo.setSupersetWithNext': cmd(`${DB}repo.ts setSupersetWithNext`, '{ exerciseId: ID, link: boolean }', 'null', (a) => repo.setSupersetWithNext(a.exerciseId, a.link)),
  'repo.setActiveProgram': cmd(`${DB}repo.ts setActiveProgram`, '{ id: ID }', 'null', (a) => repo.setActiveProgram(a.id)),
  'repo.queueNext': cmd(`${DB}repo.ts queueNext`, '{ id: ID }', 'null', (a) => repo.queueNext(a.id)),
  'repo.setInactive': cmd(`${DB}repo.ts setInactive`, '{ id: ID }', 'null', (a) => repo.setInactive(a.id)),
  'repo.endProgram': cmd(`${DB}repo.ts endProgram`, '{ id: ID }', 'ID | null (the program started after it)', (a) => repo.endProgram(a.id)),
  'repo.reopenProgram': cmd(`${DB}repo.ts reopenProgram`, '{ id: ID }', 'null', (a) => repo.reopenProgram(a.id)),
  'repo.setProgramType': cmd(`${DB}repo.ts setProgramType`, '{ id: ID, type: ProgramType }', 'null', (a) => repo.setProgramType(a.id, a.type)),
  'repo.finishDraft': cmd(`${DB}repo.ts finishDraft`, '{ id: ID, makeActive: boolean }', 'null', (a) => repo.finishDraft(a.id, a.makeActive)),
  'repo.deleteProgram': cmd(`${DB}repo.ts deleteProgram`, '{ id: ID }', 'null', (a) => repo.deleteProgram(a.id)),
  'repo.restoreProgram': cmd(`${DB}repo.ts restoreProgram`, '{ id: ID }', 'null', (a) => repo.restoreProgram(a.id)),
  'repo.copyProgram': cmd(
    `${DB}repo.ts copyProgram`,
    '{ sourceId: ID, opts: CopyOptions } (a startWeights value of null is the web’s undefined: in the map, no weight)',
    'ID',
    (a) => repo.copyProgram(a.sourceId, a.opts.startWeights ? { ...a.opts, startWeights: Object.fromEntries(Object.entries(a.opts.startWeights as Record<string, number | null>).map(([k, v]) => [k, v ?? undefined])) } : a.opts),
  ),
  'repo.addWeek': cmd(`${DB}repo.ts addWeek`, '{ programId: ID }', 'null', (a) => repo.addWeek(a.programId)),
  'repo.removeLastWeek': cmd(`${DB}repo.ts removeLastWeek`, '{ programId: ID }', 'null', (a) => repo.removeLastWeek(a.programId)),
  'repo.addCycles': cmd(`${DB}repo.ts addCycles`, '{ programId: ID, cycles: number }', 'null', (a) => repo.addCycles(a.programId, a.cycles)),
  'repo.changeSetCount': cmd(`${DB}repo.ts changeSetCount`, "{ exerciseId: ID, week: number, delta: number, scope: 'week' | 'future' }", 'null', (a) => repo.changeSetCount(a.exerciseId, a.week, a.delta, a.scope)),
  'repo.removeSet': cmd(`${DB}repo.ts removeSet`, "{ planId: ID, scope: 'week' | 'future' }", 'null', (a) => repo.removeSet(a.planId, a.scope)),
  'repo.setGoalOverride': cmd(`${DB}repo.ts setGoalOverride`, "{ planId: ID, values: GoalValues, scope: 'week' | 'future' }", 'null', (a) => repo.setGoalOverride(a.planId, a.values, a.scope)),
  'repo.clearGoalOverride': cmd(`${DB}repo.ts clearGoalOverride`, '{ planId: ID }', 'null', (a) => repo.clearGoalOverride(a.planId)),
  'repo.logSet': cmd(`${DB}repo.ts logSet`, '{ planId: ID, actual: Actuals, done?: boolean (default true) }', 'null', (a) => repo.logSet(a.planId, a.actual, a.done ?? true)),
  'repo.clearLog': cmd(`${DB}repo.ts clearLog`, '{ planId: ID }', 'null', (a) => repo.clearLog(a.planId)),
  'stats.logSetWithOutcome': cmd(`${DB}stats.ts logSetWithOutcome`, '{ planId: ID, actual: Actuals, done?: boolean (default true) }', '{ records: NewRecord[], goal: GoalResult }', (a) => logSetWithOutcome(a.planId, a.actual, a.done ?? true)),
  'repo.listPrograms': query(`${DB}repo.ts listPrograms`, '{}', '{ id, name, type, status }[]', () => programsView(), 'each entry’s program id and name, programType(program) and status'),
  'repo.getActivePrograms': query(`${DB}repo.ts getActivePrograms`, '{}', 'ID[]', async () => (await repo.getActivePrograms()).map((e) => e.program.id), 'the program ids'),
  'repo.listDrafts': query(`${DB}repo.ts listDrafts`, '{}', 'ID[]', async () => (await repo.listDrafts()).map((p) => p.id), 'the program ids'),
  'repo.listRecentlyDeleted': query(`${DB}repo.ts listRecentlyDeleted`, '{ at?: number (default now) }', 'ID[]', async (a) => (await repo.listRecentlyDeleted(a.at)).map((p) => p.id), 'the program ids'),
  'repo.programHasTraining': query(`${DB}repo.ts programHasTraining`, '{ id: ID }', 'boolean', (a) => repo.programHasTraining(a.id)),
  'repo.recommendationsFor': query(`${DB}repo.ts recommendationsFor`, '{ sourceId: ID, finishedId: ID }', 'ExerciseRecommendation[] ({ exercise, matched?, rec })', (a) => repo.recommendationsFor(a.sourceId, a.finishedId)),
  'repo.lastWeightFor': query(`${DB}repo.ts lastWeightFor`, '{ programId: ID, exerciseId: ID }', 'number | null', async (a) => repo.lastWeightFor(await repo.mustLoad(a.programId), a.exerciseId)),

  // ---------- undo and harness steps ----------
  'undo.undoable': cmd(
    `${DB}undo.ts undoable`,
    '{ op: string, args: object } (any command here)',
    "the inner operation's result; the undo function is kept under this step's number for undo.undo",
    async (a, ctx, step) => {
      const u = await undoable(() => runNested(a.op, a.args, ctx, step) as Promise<unknown>);
      ctx.undos.set(step, u.undo);
      return u.value;
    },
  ),
  'undo.undo': cmd(`${DB}undo.ts (the undo an undoable step kept)`, '{ undoable: number (its step) }', 'null', (a, ctx) => {
    const u = ctx.undos.get(a.undoable);
    if (!u) throw new Error(`step ${a.undoable} kept no undo`);
    return u();
  }),
  'fixture.failAfter': cmd(
    `${DB}repo.ts tx (runs a command, then throws in the same transaction)`,
    '{ op: string, args: object, message: string }',
    'never: throws Error(message); the transaction rolls back',
    (a, ctx, step) =>
      repo.tx(async () => {
        await runNested(a.op, a.args, ctx, step);
        throw new Error(a.message);
      }),
  ),
  'fixture.markAllPushed': cmd('src/db/db.ts syncWrite (clears every dirty mark, as a finished push does)', '{}', 'null', () =>
    db.syncWrite(async () => {
      for (const k of ALL_KINDS) await db.recordTable(k).toCollection().modify((r) => void delete r.dirty);
    }),
  ),
  'fixture.updateRow': cmd('Dexie Table.update (a plain local write: marked pending)', '{ kind: Kind, id: ID, patch: object }', 'number (rows updated)', (a) => db.recordTable(a.kind).update(a.id, a.patch)),
  'fixture.refuse': cmd(
    'src/db/db.ts syncWrite (what sync leaves for a refused edit: the row as edited, not pending, and the refused list)',
    '{ kind: Kind, id: ID, patch: object, settingsKey: string, refused: { kind, id, reason }[] }',
    'null',
    (a) =>
      db.syncWrite(async () => {
        await db.recordTable(a.kind).update(a.id, a.patch);
        await db.settings.put({ key: a.settingsKey, value: JSON.stringify(a.refused) });
      }),
  ),
  'db.setSetting': cmd('src/db/db.ts setSetting', '{ key: string, value: string }', 'null', (a) => setSetting(a.key, a.value)),

  // ---------- workouts, swaps, one-offs, notes ----------
  'workout.startWorkout': cmd(`${DB}workout.ts startWorkout`, '{ programId: ID, dayId: ID, week: number }', 'null', (a) => workout.startWorkout(a.programId, a.dayId, a.week)),
  'workout.pauseWorkout': cmd(`${DB}workout.ts pauseWorkout`, '{}', 'null', () => workout.pauseWorkout()),
  'workout.resumeWorkout': cmd(`${DB}workout.ts resumeWorkout`, '{}', 'null', () => workout.resumeWorkout()),
  'workout.finishWorkout': cmd(`${DB}workout.ts finishWorkout`, '{}', 'Workout | null', () => workout.finishWorkout()),
  'workout.discardWorkout': cmd(`${DB}workout.ts discardWorkout`, '{}', 'null', () => workout.discardWorkout()),
  'workout.updateWorkoutTimes': cmd(`${DB}workout.ts updateWorkoutTimes`, '{ id: ID, change: { startedAt?, endedAt?, activeMs? } }', 'Workout', (a) => workout.updateWorkoutTimes(a.id, a.change)),
  'workout.deleteWorkout': cmd(`${DB}workout.ts deleteWorkout`, '{ id: ID }', 'null', (a) => workout.deleteWorkout(a.id)),
  'workout.currentSession': query(`${DB}workout.ts currentSession`, '{}', 'WorkoutSession | null', () => workout.currentSession()),
  'workout.storedSession': query(`${DB}workout.ts storedSession`, '{}', 'WorkoutSession | null', () => workout.storedSession()),
  'workout.activeMs': query(`${DB}workout.ts activeMs(currentSession(), now)`, '{}', 'number | null', async () => {
    const s = await workout.currentSession();
    return s ? workout.activeMs(s) : undefined;
  }, 'activeMs of the current session at the step’s clock; null without one'),
  'swap.quickSwap': cmd(`${DB}swap.ts quickSwap`, '{ exerciseId: ID, week: number, name: string, startWeight?: number }', 'ID (the exercise to log now)', (a) => quickSwap(a.exerciseId, a.week, a.name, a.startWeight)),
  'swap.unswap': cmd(`${DB}swap.ts unswap`, '{ replacementId: ID }', 'ID | null (the exercise given back to)', (a) => unswap(a.replacementId)),
  'swap.swap': cmd(`${DB}swap.ts swap`, '{ exerciseId: ID, name: string, startWeight?: number }', 'ID', (a) => swap(a.exerciseId, a.name, a.startWeight)),
  'oneOff.startOneOff': cmd(`${DB}oneOff.ts startOneOff`, '{ input: { name: string, from?: ID } }', 'ID (the day)', (a) => startOneOff(a.input)),
  'oneOff.pastOneOffs': query(`${DB}oneOff.ts pastOneOffs`, '{ limit?: number }', 'PastOneOff[]', (a) => pastOneOffs(a.limit)),
  'notes.setExerciseNote': cmd(`${DB}notes.ts setExerciseNote`, '{ exerciseId: ID, week: number, text: string }', 'null', (a) => setExerciseNote(a.exerciseId, a.week, a.text)),
  'notes.setNoteReply': cmd(`${DB}notes.ts setNoteReply`, '{ exerciseId: ID, week: number, text: string }', 'null', (a) => setNoteReply(a.exerciseId, a.week, a.text)),
  'notes.earlierNote': query(`${DB}notes.ts earlierNote`, '{ exerciseId: ID, week: number }', 'EarlierNote | null', (a) => earlierNote(a.exerciseId, a.week)),

  // ---------- account records ----------
  'account.logBody': cmd(`${DB}account.ts logBody`, '{ input: { date, weight?, bodyFat?, unit } }', 'null', (a) => logBody(a.input)),
  'account.deleteBodyEntry': cmd(`${DB}account.ts deleteBodyEntry`, '{ id: ID }', 'null', (a) => deleteBodyEntry(a.id)),
  'account.updateAccountSettings': cmd(`${DB}account.ts updateAccountSettings`, '{ patch: Partial<Settings> }', 'null', (a) => updateAccountSettings(a.patch)),
  'account.saveTimer': cmd(`${DB}account.ts saveTimer`, '{ name: string, timer: IntervalTimer, id?: ID }', 'ID', (a) => saveTimer(a.name, a.timer, a.id)),
  'account.deleteTimer': cmd(`${DB}account.ts deleteTimer`, '{ id: ID }', 'null', (a) => deleteTimer(a.id)),
  'account.dateKey': check(`${DB}account.ts dateKey`, '{ t: number }', 'string (YYYY-MM-DD, local)', (a) => dateKey(a.t)),
  'checkIns.setCheckIn': cmd(`${DB}checkIns.ts setCheckIn`, '{ weekStart: string, values: CheckInValues }', 'null', (a) => setCheckIn(a.weekStart, a.values)),

  // ---------- what screens read (scripts/parity/views.ts) ----------
  'views.dayView': query('src/db/repo.ts loadProgram + src/domain progress, goals, setTypes, perSide, superset', '{ programId: ID, dayId: ID, week: number }', '{ currentWeek, exercises: { id, name, superset?, swapOf?, perSide, restSeconds, sets: { planId, setNumber, goal, overridden, plannedType?, status, log? }[] }[] }', (a) => dayView(a.programId, a.dayId, a.week), 'the workout screen’s day (views.ts dayView)'),
  'views.afterSet': query(`${DOM}afterSet.ts afterSet`, '{ programId: ID, dayId: ID, week: number, planId: ID, done?: boolean }', 'AfterSet', (a) => afterSetView(a.programId, a.dayId, a.week, a.planId, a.done ?? true), 'afterSet over the day as stored before the set is logged (views.ts afterSetView)'),
  'views.programView': query('src/db/repo.ts loadProgram', '{ programId: ID }', '{ name, weeks, cycleWeeks?, currentWeek, endedAt?, days: { id, name, exercises: { id, name, activeFromWeek, activeUntilWeek?, weekSetCounts }[] }[], archived: ID[], plans: number, logs: number }', (a) => programView(a.programId), 'a program’s shape (views.ts programView)'),
  'views.logsOf': query('src/db/repo.ts latestPerPlan', '{ programId: ID }', '{ id, setPlanId, week, done, weight?, reps?, time?, type? }[] (by setPlanId)', (a) => logsOf(a.programId), 'live logs, one per plan (views.ts logsOf)'),
  'views.calendar': query(`${DOM}calendar.ts trainingByDay`, '{}', '[dayKey, Done[]][] (a Map)', async () => {
    const [workouts, days, programs, exercises, logs] = await Promise.all([db.workouts.toArray(), db.days.toArray(), db.programs.toArray(), db.exercises.toArray(), db.setLogs.toArray()]);
    return trainingByDay({ workouts, days, programs, exercises, logs });
  }, 'trainingByDay over every stored workout, day, program, exercise and log, as src/ui/screens/Calendar.tsx reads them'),
  'views.exercisePlates': query(`${DOM}plates.ts usesBar, ${DOM}perSide.ts perSideOf`, '{ exerciseId: ID }', '{ usesBar: boolean, perSide: PerSide }', async (a) => {
    const e = (await db.exercises.get(a.exerciseId))!;
    return { usesBar: usesBar(e), perSide: perSideOf(e) };
  }, 'usesBar and perSideOf of the stored exercise'),
  'views.typesOf': query(`${DOM}setTypes.ts typeOf`, '{ programId: ID, exerciseId: ID, week: number }', '(SetType | null)[] (by set number)', async (a) => {
    const full = await repo.mustLoad(a.programId);
    const ex = full.exercises.find((e) => e.id === a.exerciseId)!;
    const plans = full.plans.filter((p) => p.exerciseId === a.exerciseId && p.week === a.week).sort((x, y) => x.setNumber - y.setNumber);
    return plans.map((p) => typeOf(ex, p, plans, full.logs.find((l) => l.setPlanId === p.id)) ?? null);
  }, 'typeOf for each of the exercise’s plans that week, with its log'),
  'views.histories': query(`${DOM}stats.ts buildHistories(${DB}stats.ts loadStatsInput())`, '{}', '[historyKey, ExerciseHistory][] (a Map)', async () => buildHistories(await loadStatsInput())),
  'views.weeklySummary': query(`${DOM}stats.ts weeklySummary(${DB}stats.ts loadStatsInput(), count, now)`, '{ count: number, now: number }', 'WeekSummary[]', async (a) => weeklySummary(await loadStatsInput(), a.count, a.now)),
  'views.validateStoredRows': query(`${DOM}validate.ts isValidRecord / isValidAccountRecord`, '{}', '{ [kind]: { rows: number, valid: number } }', async () => {
    const out: Record<string, { rows: number; valid: number }> = {};
    for (const k of ALL_KINDS) {
      const rows = (await db.recordTable(k).toArray()).map(({ dirty: _d, ...r }) => r);
      out[k] = { rows: rows.length, valid: rows.filter((r) => validate(k, r)).length };
    }
    return out;
  }, 'how many stored rows of each kind there are and pass the validator (sync marks left out)'),

  // ---------- pure rules (src/domain) ----------
  'calendar.dayKey': check(`${DOM}calendar.ts dayKey`, '{ t: number }', 'string (y-m-d, local, unpadded)', (a) => dayKey(a.t)),
  'stats.weekStart': check(`${DOM}stats.ts weekStart`, '{ t: number }', 'number', (a) => weekStart(a.t)),
  'workoutTimes.fromLocalInput': check(`${DOM}workoutTimes.ts fromLocalInput`, '{ value: string }', 'number | "NaN"', (a) => {
    const n = fromLocalInput(a.value);
    return Number.isNaN(n) ? 'NaN' : n;
  }, 'NaN is written as the string "NaN" (JSON has no NaN)'),
  'workoutTimes.toLocalInput': check(`${DOM}workoutTimes.ts toLocalInput`, '{ t: number }', 'string', (a) => toLocalInput(a.t)),
  'workoutTimes.retime': check(`${DOM}workoutTimes.ts retime`, '{ w: WorkoutTimes, change: Partial<WorkoutTimes> }', 'WorkoutTimes', (a) => retime(a.w, a.change)),
  'workoutTimes.timesProblem': check(`${DOM}workoutTimes.ts timesProblem`, '{ t: WorkoutTimes, at: number }', 'string | null', (a) => timesProblem(a.t, a.at)),
  'kinds.descriptor': check(`${DOM}kinds.ts KINDS and its lists`, '{}', '{ ALL_KINDS, RECORD_KINDS, ACCOUNT_KINDS, CLIENT_WRITABLE, TRAINER_UNWRITABLE, STRUCTURE_KINDS, TRAINED_KINDS, kinds: { [kind]: { set, role?, clientWritable, trainerWritable, noun, refs?, slotId } } }', () => ({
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
        const space = d.set === 'space';
        return [k, { set: d.set, role: d.role, clientWritable: d.clientWritable, trainerWritable: d.trainerWritable ?? true, noun: d.noun, refs: space ? refsOf(k as RecordKind) : undefined, slotId: space && slotIdOf(k as RecordKind) !== undefined }];
      }),
    ),
  }), 'the registry’s fields that are data (not its check functions); trainerWritable defaults to true'),
  'kinds.slotIdOf': check(`${DOM}kinds.ts slotIdOf`, '{ kind: RecordKind, row: object }', 'ID', (a) => slotIdOf(a.kind)!(a.row as BaseRecord)),
  'kinds.programOf': check(`${DOM}kinds.ts programOf`, '{ kind: RecordKind, row: object }', 'ID | null', (a) => programOf(a.kind, a.row as BaseRecord)),
  'programImport.exportKinds': check(`${DOM}programImport.ts`, '{}', '{ EXPORT_FORMAT, EXPORT_VERSION, EXPORTED_KINDS, NOT_EXPORTED }', () => ({ EXPORT_FORMAT, EXPORT_VERSION, EXPORTED_KINDS, NOT_EXPORTED })),
  'backup.formats': check(`${DOM}backup.ts`, '{}', '{ BACKUP_FORMAT, BACKUP_VERSION, MAX_FILE_BYTES, MAX_SPACE_ROWS, MAX_ACCOUNT_ROWS, MAX_SPACE_ROW_BYTES, MAX_ACCOUNT_ROW_BYTES, MAX_AHEAD_MS }', () => ({
    BACKUP_FORMAT: backup.BACKUP_FORMAT,
    BACKUP_VERSION: backup.BACKUP_VERSION,
    MAX_FILE_BYTES: backup.MAX_FILE_BYTES,
    MAX_SPACE_ROWS: backup.MAX_SPACE_ROWS,
    MAX_ACCOUNT_ROWS: backup.MAX_ACCOUNT_ROWS,
    MAX_SPACE_ROW_BYTES: backup.MAX_SPACE_ROW_BYTES,
    MAX_ACCOUNT_ROW_BYTES: backup.MAX_ACCOUNT_ROW_BYTES,
    MAX_AHEAD_MS: backup.MAX_AHEAD_MS,
  })),
  'validate.LIMITS': check(`${DOM}checks.ts LIMITS`, '{}', 'Limits', () => LIMITS),
  'db.verno': check('src/db/db.ts LiftDB version', '{}', 'number', () => db.verno),
  'oneOff.ONE_OFFS_ID': check(`${DOM}oneOff.ts ONE_OFFS_ID`, '{}', 'ID', () => ONE_OFFS_ID),
  'ids.planIdFor': check(`${DOM}ids.ts planIdFor`, '{ exerciseId: ID, week: number, setNumber: number }', 'ID', (a) => planIdFor(a.exerciseId, a.week, a.setNumber)),
  'ids.exerciseNoteIdFor': check(`${DOM}ids.ts exerciseNoteIdFor`, '{ exerciseId: ID, week: number }', 'ID', (a) => exerciseNoteIdFor(a.exerciseId, a.week)),
  'ids.noteReplyIdFor': check(`${DOM}ids.ts noteReplyIdFor`, '{ exerciseId: ID, week: number }', 'ID', (a) => noteReplyIdFor(a.exerciseId, a.week)),
  'ids.checkInIdFor': check(`${DOM}ids.ts checkInIdFor`, '{ weekStart: string }', 'ID', (a) => checkInIdFor(a.weekStart)),
  'validate.isValidRecord': check(`${DOM}validate.ts isValidRecord`, '{ kind: RecordKind, row: unknown }', 'boolean', (a) => isValidRecord(a.kind, a.row)),
  'validate.isValidAccountRecord': check(`${DOM}validate.ts isValidAccountRecord`, '{ kind: AccountKind, row: unknown }', 'boolean', (a) => isValidAccountRecord(a.kind, a.row)),
  'perSide.guessPerSide': check(`${DOM}perSide.ts guessPerSide`, '{ name: string, metric: Metric }', 'PerSide', (a) => guessPerSide(a.name, a.metric)),
  'setTypes.allowedTypes': check(`${DOM}setTypes.ts allowedTypes`, '{ metric: Metric }', 'SetType[]', (a) => allowedTypes(a.metric)),
  'setTypes.allowedLastSet': check(`${DOM}setTypes.ts allowedLastSet`, '{ metric: Metric }', 'LastSetType[]', (a) => allowedLastSet(a.metric)),
  'setTypes.lastSetFor': check(`${DOM}setTypes.ts lastSetFor`, '{ metric: Metric, lastSet?: LastSetType }', 'LastSetType | null', (a) => lastSetFor(a.metric, a.lastSet)),
  'setTypes.dropWeight': check(`${DOM}setTypes.ts dropWeight`, '{ from: number, ex: { progression: Progression } }', 'number', (a) => dropWeight(a.from, a.ex)),

  // ---------- backups and program files ----------
  // `shown` says which space the case has saved as the shown one (sync.space): both read it there.
  'backup.phoneSnapshot': cmd('src/sync/backup.ts phoneSnapshot', '{ shown: SpaceInfo | null }', 'Backup (liftlog-backup v1 file)', () => phoneSnapshot(db)),
  'backup.serverSnapshot': cmd(
    'src/sync/backup.ts serverSnapshot',
    '{ spaces: SpaceInfo[], shown: SpaceInfo | null, server: { spaces: { [spaceId]: RemoteRow[] }, account: RemoteRow[] } }',
    'Backup (liftlog-backup v1 file)',
    (a) =>
      serverSnapshot(db, {
        spaces: async () => a.spaces as SpaceInfo[],
        remote: (id: ID) => memoryRemote<RecordKind>(a.server.spaces[id] ?? []),
        account: memoryRemote<AccountKind>(a.server.account),
      }),
  ),
  'backup.setLastExportAt': cmd(`${DB}backup.ts setLastExportAt`, '{ at: number }', 'null', (a) => setLastExportAt(a.at)),
  'backup.lastExportAt': query(`${DB}backup.ts lastExportAt`, '{}', 'number | null', () => lastExportAt()),
  'backup.firstDataAt': query(`${DB}backup.ts firstDataAt`, '{}', 'number | null', () => firstDataAt()),
  'backup.applyRestore': cmd(`${DB}backup.ts applyRestore`, '{ plan: RestorePlan (programs as an array) }', 'number (rows put)', (a) => applyRestore({ ...a.plan, programs: new Set(a.plan.programs) })),
  'backup.planRestore': query(
    `${DB}backup.ts localLookup + ${DOM}backup.ts planRestore`,
    '{ section: { records: KindRows } | null, account: KindRows, asClient?: boolean }',
    'RestorePlan ({ put: { kind, row }[], space: RestoreCounts, account: RestoreCounts, programs: ID[] (a Set) })',
    async (a) => backup.planRestore(await localLookup(), a.section ? { records: kindOrdered(a.section.records) } : undefined, kindOrdered(a.account), { asClient: a.asClient }),
  ),
  'backup.backupFileName': check(`${DOM}backup.ts backupFileName`, '{ at: number }', 'string', (a) => backup.backupFileName(a.at)),
  'backup.summarize': check(`${DOM}backup.ts summarize`, '{ file: Backup }', 'string[]', (a) => backup.summarize(fileOrdered(a.file))),
  'backup.rowCount': check(`${DOM}backup.ts rowCount`, '{ rows: KindRows }', 'number', (a) => backup.rowCount(kindOrdered(a.rows))),
  'backup.parseBackup': check(`${DOM}backup.ts parseBackup`, '{ raw: unknown, now: number }', '{ backup: Backup, skipped: SkipCounts }', (a) => backup.parseBackup(fileOrdered(a.raw), a.now)),
  'backup.notABackup': check(`${DOM}backup.ts notABackup`, '{ raw: unknown }', 'string', (a) => backup.notABackup(a.raw)),
  'backup.backupNudge': check(`${DOM}backup.ts backupNudge`, '{ facts: NudgeFacts }', 'boolean', (a) => backup.backupNudge(a.facts)),
  'backup.storageLine': check(`${DOM}backup.ts storageLine`, '{ facts: StorageFacts }', 'StoragePart[]', (a) => backup.storageLine(a.facts)),
  'backup.overlay': check(`${DOM}backup.ts overlay`, '{ server: KindRows, phone: KindRows, pending: string[] (kind:id) }', 'KindRows', (a) => backup.overlay(kindOrdered(a.server), kindOrdered(a.phone), new Set(a.pending))),
  'backup.clientTraining': check(`${DOM}backup.ts clientTraining`, '{ rows: KindRows }', 'KindRows', (a) => backup.clientTraining(kindOrdered(a.rows))),
  'backup.clientMayPush': check(`${DOM}backup.ts clientMayPush`, '{ kind: RecordKind, row: object }', 'boolean', (a) => backup.clientMayPush(a.kind, a.row)),
  'backup.restoreTarget': check(`${DOM}backup.ts restoreTarget`, '{ section: BackupSpaceInfo, ctx: RestoreContext }', 'RestoreTarget', (a) => backup.restoreTarget(a.section, a.ctx)),
  'backup.describeCounts': check(`${DOM}backup.ts describeCounts`, '{ counts: RestoreCounts }', 'string', (a) => backup.describeCounts(a.counts)),
  'backup.describeSkipped': check(`${DOM}backup.ts describeSkipped`, '{ skipped: SkipCounts }', 'string | null', (a) => backup.describeSkipped(a.skipped)),
  'io.exportProgram': query(`${DB}io.ts exportProgram`, '{ programId: ID }', 'ProgramExport (liftlog v1 file)', (a) => exportProgram(a.programId)),
  'io.parseExport': check(`${DB}io.ts parseExport`, '{ raw: unknown }', 'ProgramExport', (a) => parseExport(a.raw)),
  'io.importProgram': cmd(`${DB}io.ts importProgram`, '{ data: ProgramExport }', 'ID', (a) => importProgram(a.data)),
};

export const SHOWN_SPACE_KEY = SHOWN_SPACE;
