import { DATE, LIMITS, calendarMark, id, int, isObj, num, oneOf, opt, platesCheck, str, tags, value, week, weekSetCounts, type Obj } from './checks';
import { exerciseNoteIdFor, noteReplyIdFor, planIdFor } from './ids';
import { BARS } from './plates';
import { isValidTimer } from './intervals';
import { THEME_NAMES, isHex } from './theme';
import type { AccountSettings, BaseRecord, ID, BodyEntry, CheckIn, Day, Exercise, ExerciseNote, NoteReply, Program, ProgramState, SavedTimer, SetLog, SetPlan, Workout } from './types';
import { LAST_SET_TYPES, SET_TYPES } from './types';

/*
 * Every record kind, in one place. A kind is one synced table on the phone (db.ts) and one value
 * of `kind` in the cloud. For each: the record set it belongs to (space records or account
 * records, see GLOSSARY.md), the checks a record of it must pass to be stored (validate.ts), and
 * whether a client may write it to a trainer's space.
 *
 * A space kind also has a role (KindRole): program structure, training log or program state.
 * Every space record belongs to one program (programOf), so backups and sync group rows by it.
 * It names the id fields that point at other records (refs) and, if its id is built from a slot
 * rather than fresh, how (slotId): a program import remaps ids from these.
 *
 * The local database, undo, transactions, sync, backups and import all take their lists from
 * here. The server keeps its own copy in supabase/schema.sql (kind check constraints, which kinds
 * a client may push); schema.test.ts fails until that matches this. So adding a kind is: an entry
 * here with its role and references, a Dexie version adding its table (db.ts), the SQL that test asks for, and a
 * choice about the program export (db/io.ts): exported, or not, with a reason.
 *
 * Order matters for space records: the replicator pushes kinds in this order.
 */

export type RecordSetName = 'space' | 'account';

/**
 * What a space record is to its program (GLOSSARY.md): its program structure (the plan), its
 * training log (what was done), or its program state (whether it's active, up next or ended).
 */
export type KindRole = 'structure' | 'log' | 'state';

interface KindDef<S extends RecordSetName, T extends BaseRecord> {
  set: S;
  /** Whether a client (not the trainer) may write it to a trainer's space. Account records are always their owner's to write. */
  clientWritable: boolean;
  /** false: the trainer may not write it to a client's space (only in their personal space). */
  trainerWritable?: false;
  /** How to name one in a message ("an exercise is malformed"). */
  noun: string;
  /** The kind's own fields; the id, timestamps and deletion markers are checked in validate.ts. */
  check: (d: Obj) => boolean;
  /** Only carries the record type (for typed tables in db.ts); never set. */
  row?: T;
}

/** A space kind: every space record belongs to one program (programOf). */
interface SpaceKindDef<T extends BaseRecord> extends KindDef<'space', T> {
  role: KindRole;
  /**
   * The id fields that point at another record, and its kind. `programId` is implied (programOf).
   * A group label that happens to be an id (an exercise's `supersetId`) isn't one. Read it with
   * refsOf: naming RecordKind here would make KINDS's type depend on itself.
   */
  refs?: Partial<Record<keyof T & string, string>>;
  /**
   * For a kind whose id is built from its other fields rather than fresh (one record per slot, the
   * same on every device): that id, from a row whose references are already its own.
   */
  slotId?: (row: T) => ID;
}

const space = <T extends BaseRecord>(def: Omit<SpaceKindDef<T>, 'set' | 'row'>): SpaceKindDef<T> => ({ set: 'space', ...def });
const account = <T extends BaseRecord>(def: Omit<KindDef<'account', T>, 'set' | 'row' | 'clientWritable'>): KindDef<'account', T> => ({
  set: 'account',
  clientWritable: false,
  ...def,
});

export const KINDS = {
  programs: space<Program>({
    // Only a longer length, when adding cycles (the server keeps the rest), and never a new one
    // but the hidden program of one-off workouts (domain/oneOff.ts).
    role: 'structure',
    clientWritable: true,
    noun: 'a program',
    check: (d) =>
      str(d['name'], LIMITS.name) &&
      week(d['weeks']) &&
      opt(d['notes'], (v) => str(v, LIMITS.notes)) &&
      typeof d['isTemplate'] === 'boolean' &&
      opt(d['endedAt'], num) &&
      opt(d['draft'], (v) => typeof v === 'boolean') &&
      opt(d['cycleWeeks'], week) &&
      opt(d['type'], (v) => oneOf(v, ['strength', 'cardio', 'mobility'])) &&
      opt(d['tags'], tags),
  }),
  days: space<Day>({
    // Only one-off workouts' days (the server refuses the rest).
    role: 'structure',
    clientWritable: true,
    noun: 'a day',
    check: (d) => id(d['programId']) && str(d['name'], LIMITS.name) && num(d['order']) && oneOf(d['type'], ['strength', 'cardio']) && opt(d['notes'], (v) => str(v, LIMITS.notes)),
  }),
  exercises: space<Exercise>({
    // A client can add a set (per-week set counts live on the exercise) or an exercise mid-workout.
    role: 'structure',
    refs: { dayId: 'days', replacedById: 'exercises', swapOf: 'exercises' },
    clientWritable: true,
    noun: 'an exercise',
    check: (d) => {
      const p = d['progression'];
      return (
        id(d['programId']) &&
        id(d['dayId']) &&
        str(d['name'], LIMITS.name) &&
        num(d['order']) &&
        oneOf(d['metric'], ['weight_reps', 'time', 'reps_only', 'interval']) &&
        (d['metric'] === 'interval' ? isValidTimer(d['timer']) : d['timer'] === undefined || d['timer'] === null) &&
        str(d['repRange'], 40) &&
        int(d['defaultSets'], 0, LIMITS.sets) &&
        opt(d['startWeight'], value) &&
        isObj(p) &&
        oneOf(p['type'], ['none', 'fixed_increment', 'double_progression']) &&
        num(p['increment'], 0, 1000) &&
        oneOf(p['unit'], ['lb', 'kg']) &&
        int(d['restSeconds'], 0, 3600) &&
        weekSetCounts(d['weekSetCounts']) &&
        week(d['activeFromWeek']) &&
        opt(d['activeUntilWeek'], (v) => int(v, 0, LIMITS.weeks)) &&
        opt(d['replacedById'], id) &&
        opt(d['perSide'], (v) => isObj(v) && opt(v['weight'], (b) => typeof b === 'boolean') && opt(v['amount'], (b) => typeof b === 'boolean')) &&
        opt(d['notes'], (v) => str(v, LIMITS.exerciseNote)) &&
        opt(d['bar'], (v) => oneOf(v, BARS)) &&
        opt(d['swapOf'], id) &&
        opt(d['lastSet'], (v) => oneOf(v, LAST_SET_TYPES))
      );
    },
  }),
  setPlans: space<SetPlan>({
    // Goals move with their logs.
    role: 'structure',
    refs: { exerciseId: 'exercises' },
    slotId: (s) => planIdFor(s.exerciseId, s.week, s.setNumber),
    clientWritable: true,
    noun: 'a set plan',
    check: (d) => {
      const o = d['override'];
      return (
        id(d['programId']) &&
        id(d['exerciseId']) &&
        week(d['week']) &&
        int(d['setNumber'], 1, LIMITS.sets) &&
        opt(d['goalWeight'], value) &&
        opt(d['goalReps'], value) &&
        opt(d['goalTime'], value) &&
        opt(o, (v) => isObj(v) && typeof v['propagate'] === 'boolean' && opt(v['weight'], value) && opt(v['reps'], value) && opt(v['time'], value))
      );
    },
  }),
  setLogs: space<SetLog>({
    role: 'log',
    refs: { exerciseId: 'exercises', setPlanId: 'setPlans' },
    clientWritable: true,
    noun: 'a set log',
    check: (d) =>
      id(d['programId']) &&
      id(d['exerciseId']) &&
      id(d['setPlanId']) &&
      week(d['week']) &&
      num(d['date'], 0) &&
      typeof d['done'] === 'boolean' &&
      opt(d['actualWeight'], value) &&
      opt(d['actualReps'], value) &&
      opt(d['actualTime'], value) &&
      opt(d['actualRounds'], value) &&
      opt(d['note'], (v) => str(v, 1000)) &&
      opt(d['type'], (v) => oneOf(v, SET_TYPES)),
  }),
  exerciseNotes: space<ExerciseNote>({
    // Written by whoever is training, while they train. In a client's space that's the client: the
    // trainer answers with a note reply instead.
    role: 'log',
    refs: { exerciseId: 'exercises' },
    slotId: (n) => exerciseNoteIdFor(n.exerciseId, n.week),
    clientWritable: true,
    trainerWritable: false,
    noun: 'an exercise note',
    check: (d) => id(d['programId']) && id(d['exerciseId']) && week(d['week']) && str(d['text'], LIMITS.exerciseNote),
  }),
  noteReplies: space<NoteReply>({
    // The trainer's answer to a client's workout note.
    role: 'log',
    refs: { exerciseId: 'exercises' },
    slotId: (n) => noteReplyIdFor(n.exerciseId, n.week),
    clientWritable: false,
    noun: 'a note reply',
    check: (d) => id(d['programId']) && id(d['exerciseId']) && week(d['week']) && str(d['text'], LIMITS.exerciseNote),
  }),
  workouts: space<Workout>({
    role: 'log',
    refs: { dayId: 'days' },
    clientWritable: true,
    noun: 'a workout',
    check: (d) => id(d['programId']) && id(d['dayId']) && week(d['week']) && num(d['startedAt'], 0) && num(d['endedAt'], 0) && num(d['activeMs'], 0, 7 * 86400_000),
  }),
  programStates: space<ProgramState>({
    // Which program is active, up next or ended: the client's to choose.
    role: 'state',
    refs: { after: 'programs' },
    clientWritable: true,
    noun: 'a program state',
    check: (d) => id(d['programId']) && oneOf(d['status'], ['active', 'next', 'inactive', 'ended']) && opt(d['after'], id) && opt(d['endedAt'], num),
  }),
  bodyEntries: account<BodyEntry>({
    noun: 'a body weight entry',
    check: (d) =>
      typeof d['date'] === 'string' && DATE.test(d['date']) && oneOf(d['unit'], ['lb', 'kg']) && opt(d['weight'], (v) => num(v, 1, 1500)) && opt(d['bodyFat'], (v) => num(v, 1, 80)),
  }),
  accountSettings: account<AccountSettings>({
    noun: 'account settings',
    check: (d) =>
      opt(d['unit'], (v) => oneOf(v, ['lb', 'kg'])) &&
      opt(d['mark'], calendarMark) &&
      opt(d['workoutView'], (v) => oneOf(v, ['programs', 'combined'])) &&
      opt(d['theme'], (v) => oneOf(v, THEME_NAMES)) &&
      opt(d['customTheme'], (v) => isObj(v) && isHex(v['base']) && isHex(v['ink']) && isHex(v['accent'])) &&
      opt(d['countdown'], (v) => typeof v === 'number' && [0, 3, 5, 10].includes(v)) &&
      opt(d['plates'], platesCheck),
  }),
  timers: account<SavedTimer>({
    noun: 'a timer',
    check: (d) => str(d['name'], LIMITS.name) && isValidTimer(d['timer']),
  }),
  checkIns: account<CheckIn>({
    noun: 'a check-in',
    check: (d) => {
      const rating = (v: unknown) => opt(v, (x) => int(x, 1, 5));
      const has = (v: unknown) => v !== undefined && v !== null;
      return (
        typeof d['weekStart'] === 'string' &&
        DATE.test(d['weekStart']) &&
        rating(d['sleep']) &&
        rating(d['soreness']) &&
        rating(d['energy']) &&
        opt(d['text'], (v) => str(v, LIMITS.checkIn)) &&
        (has(d['sleep']) || has(d['soreness']) || has(d['energy']) || (typeof d['text'] === 'string' && d['text'].trim() !== ''))
      );
    },
  }),
};

type Kinds = typeof KINDS;

/** Every synced kind, of either record set. */
export type Kind = keyof Kinds;
/** The kinds of one record set. */
export type KindIn<S extends RecordSetName> = { [K in Kind]: Kinds[K]['set'] extends S ? K : never }[Kind];
/** Space records' kinds (`records.kind` in the cloud). */
export type RecordKind = KindIn<'space'>;
/** Account records' kinds (`account_records.kind` in the cloud). */
export type AccountKind = KindIn<'account'>;
/** The record type stored under `K`. */
export type RowOf<K extends Kind> = NonNullable<Kinds[K]['row']>;

export const ALL_KINDS = Object.keys(KINDS) as readonly Kind[];

const kindsIn = <S extends RecordSetName>(set: S) => ALL_KINDS.filter((k): k is KindIn<S> => KINDS[k].set === set);

/** Space records' kinds, in push order. */
export const RECORD_KINDS = kindsIn('space');
/** Account records' kinds: they follow the person, not a space, so switching spaces keeps them. */
export const ACCOUNT_KINDS = kindsIn('account');

/** What a client may write to a trainer's space (the server refuses anything else). */
export const CLIENT_WRITABLE = RECORD_KINDS.filter((k) => KINDS[k].clientWritable);

/** What a trainer may not write to a client's space (the server refuses it row by row; fine in their personal space). */
export const TRAINER_UNWRITABLE = RECORD_KINDS.filter((k) => KINDS[k].trainerWritable === false);

/** Program structure: the plan, the trainer's in a client's space. */
export const STRUCTURE_KINDS = RECORD_KINDS.filter((k) => KINDS[k].role === 'structure');

/**
 * The kinds whose rows say a program was trained in: training log the client writes. Note
 * replies are the trainer's, and a program state isn't a log.
 */
export const TRAINED_KINDS = RECORD_KINDS.filter((k) => KINDS[k].role === 'log' && KINDS[k].clientWritable);

/** The program a space record belongs to: a program's own id, every other kind's `programId`. */
export const programOf = (kind: RecordKind, row: BaseRecord): ID | undefined => (kind === 'programs' ? row.id : (row as { programId?: ID }).programId);

/** A space kind's references: id field → the kind it points at (see SpaceKindDef.refs). `programId` is implied. */
export const refsOf = (kind: RecordKind): Partial<Record<string, RecordKind>> => (KINDS[kind].refs ?? {}) as Partial<Record<string, RecordKind>>;

/** A space kind's slot id (see SpaceKindDef.slotId), when its ids are built from its fields. */
export const slotIdOf = (kind: RecordKind): ((row: BaseRecord) => ID) | undefined => (KINDS[kind] as { slotId?: (row: BaseRecord) => ID }).slotId;
