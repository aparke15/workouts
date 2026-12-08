import { generatePlans } from './goals';
import { planIdFor } from './ids';
import { countsForCopy } from './swap';
import type { Day, Exercise, ID, Program, SetPlan } from './types';

/*
 * A trainer assigning one of their programs to a client: a fresh copy, built in memory and sent
 * straight to the client's space. The trainer's program is only read, never changed.
 */

export interface ProgramSource {
  program: Program;
  /** Live days and exercises (as loadProgram gives them). */
  days: Day[];
  exercises: Exercise[];
  /** Live plans, for goal overrides. */
  plans: SetPlan[];
}

export interface CopyRecords {
  program: Program;
  days: Day[];
  exercises: Exercise[];
  setPlans: SetPlan[];
}

export interface AssignOptions {
  name: string;
  /** Keep start weights and per-set goal changes. Off: the client starts with no weights. */
  keepWeights: boolean;
  now: number;
  newId: () => ID;
}

/**
 * Whether an exercise carries over when a program is copied (to assign, duplicate or start the
 * next block). A copy starts fresh at week 1 with the program's lasting shape, so what was only
 * for some weeks stays behind: a swapped-out exercise (its replacement takes its place), and one
 * that ends before the program does: added "just this time" in a workout, or the replacement
 * of one. An exercise added partway through with no end does carry over, from week 1.
 */
export const staysInCopy = (ex: Exercise): boolean => ex.replacedById === undefined && ex.activeUntilWeek === undefined;

/**
 * A new program with new ids, as of week 1: the same days and exercises (see staysInCopy: a
 * swapped-out exercise's replacement becomes a normal one, a just-this-time one is left
 * behind), every set planned, no logs. Never a draft, a template or ended, and without the
 * trainer's tags.
 */
export function copyForAssigning(src: ProgramSource, opts: AssignOptions): CopyRecords {
  const t = opts.now;
  const stamp = { createdAt: t, updatedAt: t };
  const programId = opts.newId();
  // The trainer's library tags stay in their library: the client never sees them.
  const { draft: _d, endedAt: _e, deletedAt: _x, tags: _t, ...rest } = src.program;
  const program: Program = { ...rest, ...stamp, id: programId, name: opts.name, isTemplate: false };

  const dayIds = new Map<ID, ID>();
  const days = src.days.map((d): Day => {
    const id = opts.newId();
    dayIds.set(d.id, id);
    return { ...d, ...stamp, id, programId };
  });

  const exercises: Exercise[] = [];
  const setPlans: SetPlan[] = [];
  for (const ex of src.exercises) {
    const dayId = dayIds.get(ex.dayId);
    if (!dayId || !staysInCopy(ex) || ex.deletedAt !== undefined) continue;
    const id = opts.newId();
    const copy: Exercise = {
      ...ex,
      ...stamp,
      id,
      programId,
      dayId,
      startWeight: opts.keepWeights ? ex.startWeight : undefined,
      weekSetCounts: countsForCopy(ex, src.exercises),
      activeFromWeek: 1,
    };
    exercises.push(copy);

    const overrides = opts.keepWeights
      ? src.plans
          .filter((p) => p.exerciseId === ex.id && p.override && p.deletedAt === undefined)
          .map((p): SetPlan => ({ ...p, ...stamp, id: planIdFor(id, p.week, p.setNumber), programId, exerciseId: id }))
      : [];
    const r = generatePlans({ exercise: copy, programWeeks: program.weeks, plans: overrides, logs: [], frozenWeeks: new Set(), currentWeek: 1 });
    const byId = new Map(overrides.filter((p) => !r.remove.includes(p.id)).map((p) => [p.id, p]));
    for (const u of r.update) {
      const p = byId.get(u.id);
      if (p) byId.set(u.id, { ...p, goalWeight: u.goals.goalWeight, goalReps: u.goals.goalReps, goalTime: u.goals.goalTime });
    }
    for (const d of r.create) byId.set(planIdFor(id, d.week, d.setNumber), { ...d, ...stamp, id: planIdFor(id, d.week, d.setNumber), programId, exerciseId: id });
    setPlans.push(...[...byId.values()].sort((a, b) => a.week - b.week || a.setNumber - b.setNumber));
  }
  return { program, days, exercises, setPlans };
}
