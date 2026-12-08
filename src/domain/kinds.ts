import { DATE, LIMITS, calendarMark, id, int, isObj, num, oneOf, opt, platesCheck, str, tags, value, week, weekSetCounts, type Obj } from './checks';
import { BARS } from './plates';
import { isValidTimer } from './intervals';
import { THEME_NAMES, isHex } from './theme';
import type { AccountSettings, BaseRecord, BodyEntry, CheckIn, Day, Exercise, ExerciseNote, NoteReply, Program, ProgramState, SavedTimer, SetLog, SetPlan, Workout } from './types';

/*
 * Every record kind, in one place. A kind is one synced table on the phone (db.ts) and one value
 * of `kind` in the cloud. For each: the record set it belongs to (space records or account
 * records, see GLOSSARY.md), the checks a record of it must pass to be stored (validate.ts), and
 * whether a client may write it to a trainer's space.
 *
 * The local database, undo, transactions, sync and import all take their lists from here. The
 * server keeps its own copy in supabase/schema.sql (kind check constraints, which kinds a client
 * may push); schema.test.ts fails until that matches this. So adding a kind is: an entry here, a
 * Dexie version adding its table (db.ts), and the SQL that test asks for.
 *
 * Order matters for space records: the replicator pushes kinds in this order.
 */

export type RecordSetName = 'space' | 'account';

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

const space = <T extends BaseRecord>(def: Omit<KindDef<'space', T>, 'set' | 'row'>): KindDef<'space', T> => ({ set: 'space', ...def });
const account = <T extends BaseRecord>(def: Omit<KindDef<'account', T>, 'set' | 'row' | 'clientWritable'>): KindDef<'account', T> => ({
  set: 'account',
  clientWritable: false,
  ...def,
});

export const KINDS = {
  programs: space<Program>({
    // Only a longer length, when adding cycles (the server keeps the rest), and never a new one
    // but the hidden program of one-off workouts (domain/oneOff.ts).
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
    clientWritable: true,
    noun: 'a day',
    check: (d) => id(d['programId']) && str(d['name'], LIMITS.name) && num(d['order']) && oneOf(d['type'], ['strength', 'cardio']) && opt(d['notes'], (v) => str(v, LIMITS.notes)),
  }),
  exercises: space<Exercise>({
    // A client can add a set (per-week set counts live on the exercise) or an exercise mid-workout.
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
        opt(d['swapOf'], id)
      );
    },
  }),
  setPlans: space<SetPlan>({
    // Goals move with their logs.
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
      opt(d['note'], (v) => str(v, 1000)),
  }),
  exerciseNotes: space<ExerciseNote>({
    // Written by whoever is training, while they train. In a client's space that's the client: the
    // trainer answers with a note reply instead.
    clientWritable: true,
    trainerWritable: false,
    noun: 'an exercise note',
    check: (d) => id(d['programId']) && id(d['exerciseId']) && week(d['week']) && str(d['text'], LIMITS.exerciseNote),
  }),
  noteReplies: space<NoteReply>({
    // The trainer's answer to a client's workout note.
    clientWritable: false,
    noun: 'a note reply',
    check: (d) => id(d['programId']) && id(d['exerciseId']) && week(d['week']) && str(d['text'], LIMITS.exerciseNote),
  }),
  workouts: space<Workout>({
    clientWritable: true,
    noun: 'a workout',
    check: (d) => id(d['programId']) && id(d['dayId']) && week(d['week']) && num(d['startedAt'], 0) && num(d['endedAt'], 0) && num(d['activeMs'], 0, 7 * 86400_000),
  }),
  programStates: space<ProgramState>({
    // Which program is active, up next or ended: the client's to choose.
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
