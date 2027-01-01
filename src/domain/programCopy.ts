import { LIMITS } from './checks';
import { choicePerSet } from './goalMerge';
import { generatePlans } from './goals';
import { planIdFor } from './ids';
import { swapWeek } from './swap';
import type { Day, Exercise, ID, Program, SetPlan } from './types';

/*
 * A Program copy (see GLOSSARY.md): a new program made from another's lasting shape, as of week
 * 1, built in memory. Duplicating, saving as a template, starting from a saved program, starting
 * the next program and assigning to a client all copy through here; the caller only stores the
 * records (or pushes them to a client's space). The source is only read.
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

/**
 * - `keep`: start weights and goal changes (overrides) come along. If the source has several plans
 *   for one set, the goal chosen last does.
 * - `clear`: no start weights and no goal changes.
 * - `startWeights`: an exercise in the map (by source id) starts at the map's value (undefined:
 *   no weight goal); one missing from it keeps the source's. New start weights mean old goal
 *   changes no longer apply, so none come along.
 */
export type CopyWeights = 'keep' | 'clear' | { startWeights: Record<ID, number | undefined> };

export interface CopyOptions {
  name: string;
  /** `client`: into a client's space, which leaves the trainer's library tags behind. */
  into: 'library' | 'client';
  isTemplate?: boolean;
  /** Copy into a draft, to edit before creating it. */
  draft?: boolean;
  weights: CopyWeights;
  newId: () => ID;
  now: number;
}

/**
 * Whether an exercise carries over when a program is copied. A copy starts fresh at week 1 with
 * the program's lasting shape, so what was only for some weeks stays behind: a swapped-out
 * exercise (its replacement takes its place), and one that ends before the program does: added
 * "just this time" in a workout, the replacement of one, or a quick swap. An exercise added
 * partway through with no end does carry over, from week 1.
 */
export const staysInCopy = (ex: Exercise): boolean => ex.replacedById === undefined && ex.activeUntilWeek === undefined;

/**
 * An exercise's set counts for a copy of the program: the weeks it gave to a quick swap are
 * left out (the swap was for that week only, and isn't copied).
 */
export function countsForCopy(ex: Exercise, exercises: Exercise[]): Record<number, number> {
  const swapped = new Set(exercises.filter((e) => e.swapOf === ex.id && e.deletedAt === undefined).map(swapWeek));
  return Object.fromEntries(Object.entries(ex.weekSetCounts).filter(([w]) => !swapped.has(Number(w))));
}

/** A new program with new ids, as of week 1: see the module comment and staysInCopy. */
export function copyProgram(src: ProgramSource, opts: CopyOptions): CopyRecords {
  const stamp = { createdAt: opts.now, updatedAt: opts.now };
  const programId = opts.newId();
  // Reset: a copy is never a draft (unless asked), ended or deleted. Tags stay in the trainer's library.
  const { draft: _d, endedAt: _e, deletedAt: _x, tags, ...rest } = src.program;
  const program: Program = {
    ...rest,
    ...(opts.into === 'library' && tags?.length ? { tags: [...tags] } : {}),
    ...stamp,
    id: programId,
    name: opts.name.slice(0, LIMITS.name),
    isTemplate: opts.isTemplate ?? false,
    ...(opts.draft ? { draft: true } : {}),
  };

  const dayIds = new Map<ID, ID>();
  const days = src.days.map((d): Day => {
    const id = opts.newId();
    dayIds.set(d.id, id);
    return { ...d, ...stamp, id, programId };
  });

  const { weights } = opts;
  const startWeight = (ex: Exercise): number | undefined =>
    weights === 'keep' ? ex.startWeight : weights === 'clear' ? undefined : ex.id in weights.startWeights ? weights.startWeights[ex.id] : ex.startWeight;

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
      startWeight: startWeight(ex),
      weekSetCounts: countsForCopy(ex, src.exercises),
      activeFromWeek: 1,
    };
    exercises.push(copy);

    const plan = (p: Omit<SetPlan, 'id' | 'createdAt' | 'updatedAt' | 'programId' | 'exerciseId'>): SetPlan => ({
      ...p,
      ...stamp,
      id: planIdFor(id, p.week, p.setNumber),
      programId,
      exerciseId: id,
    });
    const overrides =
      weights === 'keep'
        ? choicePerSet(src.plans.filter((p) => p.exerciseId === ex.id && p.deletedAt === undefined))
            .filter((p) => p.override)
            .map(({ id: _i, createdAt: _c, updatedAt: _u, programId: _p, exerciseId: _x, ...p }) => plan(p))
        : [];
    const r = generatePlans({ exercise: copy, programWeeks: program.weeks, plans: overrides, logs: [], frozenWeeks: new Set(), currentWeek: 1 });
    const byId = new Map(overrides.filter((p) => !r.remove.includes(p.id)).map((p) => [p.id, p]));
    for (const u of r.update) {
      const p = byId.get(u.id);
      if (p) byId.set(u.id, { ...p, goalWeight: u.goals.goalWeight, goalReps: u.goals.goalReps, goalTime: u.goals.goalTime });
    }
    for (const d of r.create) byId.set(planIdFor(id, d.week, d.setNumber), plan(d));
    setPlans.push(...[...byId.values()].sort((a, b) => a.week - b.week || a.setNumber - b.setNumber));
  }
  return { program, days, exercises, setPlans };
}
