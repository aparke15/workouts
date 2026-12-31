import type { PerSide } from './perSide';
import type { Bar, PlateSet } from './plates';
import type { IntervalTimer } from './intervals';
import type { CustomTheme, ThemeName } from './theme';

export type ID = string;

/** Every stored record. Timestamps are epoch ms; `updatedAt` drives last-write-wins sync in phase 2. */
export interface BaseRecord {
  id: ID;
  createdAt: number;
  updatedAt: number;
  deletedAt?: number;
}

export type DayType = 'strength' | 'cardio';
/** `interval`: a timer (tabata, EMOM, AMRAP or a combination) run as one set; see domain/intervals.ts. */
export type Metric = 'weight_reps' | 'time' | 'reps_only' | 'interval';
/** Library entries are exercises, not timers. */
export type LibraryMetric = Exclude<Metric, 'interval'>;
export type Unit = 'lb' | 'kg';
/** What kind of set a set was. Unset: a normal work set. See domain/setTypes.ts. */
export const SET_TYPES = ['warmup', 'drop', 'failure', 'amrap'] as const;
export type SetType = (typeof SET_TYPES)[number];
/** What the last set of every week can be planned as. */
export const LAST_SET_TYPES = ['amrap', 'drop', 'failure'] as const;
export type LastSetType = (typeof LAST_SET_TYPES)[number];

export type ProgressionType = 'none' | 'fixed_increment' | 'double_progression';

export interface Progression {
  type: ProgressionType;
  /** Weight added per step (in `unit`). */
  increment: number;
  unit: Unit;
}

/** What a program trains. One program of each type can be active at a time. */
export type ProgramType = 'strength' | 'cardio' | 'mobility';

export interface Program extends BaseRecord {
  name: string;
  /** Missing on programs from before types: they're strength. */
  type?: ProgramType;
  weeks: number;
  notes: string;
  isTemplate: boolean;
  /** Set when the program is finished. Ended programs are frozen: nothing regenerates. */
  endedAt?: number;
  /**
   * Being set up and not created yet: editable like any program, but left out of program lists
   * and never the active program until finishDraft. Discarding one deletes it.
   */
  draft?: boolean;
  /** Weeks in one cycle, set when cycles are first added (the program's length before that). */
  cycleWeeks?: number;
  /** The trainer's library tags (domain/tags.ts). Never copied into a client's space. */
  tags?: string[];
}

/**
 * Where a program stands in its space: synced, and writable by the trainer and the client alike
 * (unlike the program itself). One per program; its id is the program's id. A program with no
 * state is inactive, or ended if it has the older `Program.endedAt`.
 */
export type ProgramStatus = 'active' | 'next' | 'inactive' | 'ended';

export interface ProgramState extends BaseRecord {
  programId: ID;
  status: ProgramStatus;
  /** For 'next': the program it follows. It becomes active when that one ends. */
  after?: ID;
  /** For 'ended'. */
  endedAt?: number;
}

export interface Day extends BaseRecord {
  programId: ID;
  name: string;
  order: number;
  type: DayType;
  notes?: string;
}

export interface Exercise extends BaseRecord {
  programId: ID;
  dayId: ID;
  name: string;
  order: number;
  metric: Metric;
  /** e.g. "8-12", "10", "30s-45s", "20m". */
  repRange: string;
  defaultSets: number;
  /** Week-1 goal weight. Undefined = no weight goal until one is set. */
  startWeight?: number;
  progression: Progression;
  restSeconds: number;
  /** Per-week set count that differs from `defaultSets`. Keys are week numbers. */
  weekSetCounts: Record<number, number>;
  /** First week this exercise appears in (set by swaps). */
  activeFromWeek: number;
  /** Last week this exercise appears in (set when swapped out). */
  activeUntilWeek?: number;
  /** When swapped out, the replacement exercise. History stays on this record. */
  replacedById?: ID;
  /** For the `interval` metric: the timer each set runs. */
  timer?: IntervalTimer;
  /** What's per side (see domain/perSide.ts). Unset: guessed from the name. */
  perSide?: PerSide;
  /**
   * Exercises next to each other on a day with the same value are a superset: one set of each in
   * turn, resting after each round (see domain/superset.ts). Unset: on its own.
   */
  supersetId?: ID;
  /** The trainer's notes on how to do it (cues, setup, tempo). Written with the program. */
  notes?: string;
  /** The bar it's loaded on, for the plates to load (see domain/plates.ts). Unset: guessed from the name. */
  bar?: Bar;
  /**
   * A quick swap (see domain/swap.ts): this exercise stands in for the planned one with this id,
   * in its one week (activeFromWeek = activeUntilWeek).
   */
  swapOf?: ID;
  /** The last set of every week is planned as this (see domain/setTypes.ts). Unset: normal. */
  lastSet?: LastSetType;
}

export interface GoalValues {
  weight?: number;
  reps?: number;
  /** Seconds. */
  time?: number;
}

export interface GoalOverride extends GoalValues {
  /**
   * false = "this week only": later weeks keep progressing from the generated value.
   * true = "this week + all future weeks": later weeks progress from this value.
   */
  propagate: boolean;
}

export interface SetPlan extends BaseRecord {
  programId: ID;
  exerciseId: ID;
  week: number;
  setNumber: number;
  /** Generated goals. The effective goal is `override ?? generated`. */
  goalWeight?: number;
  goalReps?: number;
  goalTime?: number;
  override?: GoalOverride;
  /**
   * When someone last set or cleared `override` (epoch ms). Only a person's choice changes it, so
   * it says whose goal is the latest when two phones meet (goalMerge.ts). Unset: nobody has since
   * goals got a time.
   */
  overrideAt?: number;
}

/** What a set is logged as. */
export interface Actuals {
  weight?: number;
  reps?: number;
  time?: number;
  /** Interval sets: AMRAP or EMOM rounds. */
  rounds?: number;
  /** Unset: a normal work set. */
  type?: SetType;
}

export interface SetLog extends BaseRecord {
  programId: ID;
  exerciseId: ID;
  setPlanId: ID;
  week: number;
  date: number;
  actualWeight?: number;
  actualReps?: number;
  actualTime?: number;
  /** Interval sets: AMRAP rounds, or EMOM rounds completed. */
  actualRounds?: number;
  /** false = skipped. */
  done: boolean;
  note?: string;
  /** As logged (the planned type unless the lifter changed it). Unset: normal. */
  type?: SetType;
}

/**
 * What the person training wrote about an exercise in one workout (one week of it). One per
 * exercise and week: its id is exerciseNoteIdFor(exerciseId, week), so two phones writing the
 * same note update one record. Emptied, it's deleted.
 */
export interface ExerciseNote extends BaseRecord {
  programId: ID;
  exerciseId: ID;
  week: number;
  text: string;
}

/**
 * A trainer's answer to a client's workout note: one per exercise and week, like the note (its id
 * is noteReplyIdFor(exerciseId, week)). Only the trainer writes it; emptied, it's deleted.
 */
export interface NoteReply extends BaseRecord {
  programId: ID;
  exerciseId: ID;
  week: number;
  text: string;
}

/**
 * A finished workout: one day of a program (or a one-off, see domain/oneOff.ts), started and
 * finished on a phone. Marks the calendar. Its times can be fixed later (domain/workoutTimes.ts).
 */
export interface Workout extends BaseRecord {
  programId: ID;
  dayId: ID;
  week: number;
  startedAt: number;
  endedAt: number;
  /** Time spent working out: endedAt − startedAt minus pauses. */
  activeMs: number;
}

export interface Setting {
  key: string;
  value: string;
}

export const isActive = <T extends BaseRecord>(r: T): boolean => r.deletedAt === undefined;

// ---------- personal records: the account's own, whichever space is showing ----------


/** A day's weigh-in. One per day: its id is `w-<date>`, so a second one that day replaces the first. */
export interface BodyEntry extends BaseRecord {
  /** The day, local time: YYYY-MM-DD. */
  date: string;
  weight?: number;
  unit: Unit;
  /** Percent. */
  bodyFat?: number;
}

/** Dot colors. `accent` is the theme's own; `white` is the text color (white on dark themes, near black on light). */
export const MARK_COLORS = ['accent', 'red', 'orange', 'yellow', 'lime', 'green', 'teal', 'blue', 'indigo', 'purple', 'pink', 'brown', 'gray', 'white'] as const;
export type MarkColor = (typeof MARK_COLORS)[number];

/** How a day with a finished workout looks on the calendar. */
export type CalendarMark = { kind: 'color'; color: MarkColor } | { kind: 'emoji'; emoji: string };

/** One per account (id `settings`). Anything missing is the default. */
export interface AccountSettings extends BaseRecord {
  /** For new exercises and weigh-ins. Each exercise keeps its own unit. Default lb. */
  unit?: Unit;
  /** Default: a green dot. */
  mark?: CalendarMark;
  /** How the workout tab shows several active programs. Default by program. */
  workoutView?: 'programs' | 'combined';
  /** The app's colors (see domain/theme.ts). Default midnight. */
  theme?: ThemeName;
  /** The colors of the "custom" theme, kept when another theme is picked. */
  customTheme?: CustomTheme;
  /** Seconds of "get ready" before a timed set or an interval timer starts (0: none). Default 5. */
  countdown?: Countdown;
  /** The bar and plate sizes at the gym, per unit (see domain/plates.ts). A missing unit is the default. */
  plates?: Partial<Record<Unit, PlateSet>>;
}

export const COUNTDOWNS = [0, 3, 5, 10] as const;
export type Countdown = (typeof COUNTDOWNS)[number];

/** A timer saved to the account, to run on its own (see domain/intervals.ts). */
export interface SavedTimer extends BaseRecord {
  name: string;
  timer: IntervalTimer;
}

/** How a week felt, 1 to 5 (soreness: 1 none, 5 very sore). */
export type Rating = 1 | 2 | 3 | 4 | 5;

/**
 * A weekly check-in: the account's own (like body weight), shared with a trainer only if the
 * client turns that on, per trainer. One per week: its id is checkInIdFor(weekStart).
 */
export interface CheckIn extends BaseRecord {
  /** The local Sunday that starts the week, YYYY-MM-DD (weeks run Sunday to Saturday). */
  weekStart: string;
  sleep?: Rating;
  soreness?: Rating;
  energy?: Rating;
  /** Anything the trainer should know. */
  text?: string;
}
