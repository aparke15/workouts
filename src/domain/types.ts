export type ID = string;

/** Every stored record. Timestamps are epoch ms; `updatedAt` drives last-write-wins sync in phase 2. */
export interface BaseRecord {
  id: ID;
  createdAt: number;
  updatedAt: number;
  deletedAt?: number;
}

export type DayType = 'strength' | 'cardio';
export type Metric = 'weight_reps' | 'time' | 'reps_only';
export type Unit = 'lb' | 'kg';
export type ProgressionType = 'none' | 'fixed_increment' | 'double_progression';

export interface Progression {
  type: ProgressionType;
  /** Weight added per step (in `unit`). */
  increment: number;
  unit: Unit;
}

export interface Program extends BaseRecord {
  name: string;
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
  /** false = skipped. */
  done: boolean;
  note?: string;
}

/** A finished workout: one day of a program, started and finished on a phone. Marks the calendar. */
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
