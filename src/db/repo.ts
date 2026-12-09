import { db, newId, now, getSetting, ACTIVE_PROGRAM, TABLES } from './db';
import { generatePlans, setCountForWeek, isExerciseInWeek } from '../domain/goals';
import { planIdFor } from '../domain/ids';
import { countsForCopy, staysInCopy } from '../domain/programCopy';
import { cleanTags } from '../domain/tags';
import { currentWeek, frozenWeeksFor, type ProgramSnapshot } from '../domain/progress';
import { activeOf, effectiveState, entriesOf, programType, resolved, transition, type ProgramAction, type ProgramEntry, type Transition } from '../domain/programState';
import { normalizeName, recommendStartWeight, type LoggedSet, type Recommendation } from '../domain/recommend';
import { parseRepRange } from '../domain/repRange';
import { LIMITS } from '../domain/validate';
import { linkToNext } from '../domain/superset';
import { countsGivenBack, giverOf, todaySwap, withWeekCount } from '../domain/swap';
import type { PerSide } from '../domain/perSide';
import type { Bar } from '../domain/plates';
import type { IntervalTimer } from '../domain/intervals';
import type {
  Actuals,
  Day,
  DayType,
  Exercise,
  GoalValues,
  ID,
  Metric,
  Program,
  ProgramState,
  ProgramType,
  Progression,
  SetLog,
  SetPlan,
} from '../domain/types';

/** Runs `fn` in one read-write transaction over every table (nested calls join it). */
export function tx<T>(fn: () => Promise<T>): Promise<T> {
  return db.transaction('rw', [...TABLES], fn);
}

const live = <T extends { deletedAt?: number }>(rows: T[]) => rows.filter((r) => r.deletedAt === undefined);

/** One log per planned set. Two devices can log the same set while offline; the latest edit wins. */
export function latestPerPlan(logs: SetLog[]): SetLog[] {
  const best = new Map<ID, SetLog>();
  for (const l of logs) {
    const b = best.get(l.setPlanId);
    if (!b || l.updatedAt > b.updatedAt || (l.updatedAt === b.updatedAt && l.id > b.id)) best.set(l.setPlanId, l);
  }
  return logs.filter((l) => best.get(l.setPlanId) === l);
}

export interface FullProgram extends ProgramSnapshot {
  program: Program;
  /** Exercises that are archived (deleted) or swapped out; kept for restore and history. */
  archived: Exercise[];
  currentWeek: number;
}

/**
 * Loads a program and its live records. Plans/logs are limited to live exercises on live days,
 * so archived things don't count toward progress.
 */
export async function loadProgram(programId: ID): Promise<FullProgram | undefined> {
  const stored = await db.programs.get(programId);
  if (!stored || stored.deletedAt !== undefined) return undefined;
  const program = withState(stored, await db.programStates.get(programId));
  const days = live(await db.days.where('programId').equals(programId).toArray());
  const dayIds = new Set(days.map((d) => d.id));
  const allEx = await db.exercises.where('programId').equals(programId).toArray();
  const exercises = live(allEx).filter((e) => dayIds.has(e.dayId));
  const exIds = new Set(exercises.map((e) => e.id));
  // (Deletion markers from a deleted account carry no name: they aren't restorable.)
  const archived = allEx.filter((e) => dayIds.has(e.dayId) && typeof e.name === 'string' && (e.deletedAt !== undefined || e.replacedById !== undefined));
  const exById = new Map(exercises.map((e) => [e.id, e]));
  const plans = live(await db.setPlans.where('programId').equals(programId).toArray()).filter((p) => {
    const ex = exById.get(p.exerciseId);
    return ex !== undefined && isExerciseInWeek(ex, p.week, program.weeks);
  });
  const logs = latestPerPlan(live(await db.setLogs.where('programId').equals(programId).toArray()).filter((l) => exIds.has(l.exerciseId)));
  const snap: ProgramSnapshot = { weeks: program.weeks, days, exercises, plans, logs };
  return { ...snap, program, archived, currentWeek: currentWeek(snap) };
}

async function mustLoad(programId: ID): Promise<FullProgram> {
  const p = await loadProgram(programId);
  if (!p) throw new Error('program not found');
  return p;
}

/** Brings every exercise's set plans in line with its defaults. Frozen weeks and overrides are untouched. */
export async function regenerate(programId: ID): Promise<void> {
  await tx(async () => {
    const program = await db.programs.get(programId);
    if (!program || effectiveState(program, await db.programStates.get(programId)).status === 'ended') return;
    const full = await mustLoad(programId);
    // Use all live plans of each exercise (not just in-window) so out-of-window ones get cleaned up.
    const allPlans = live(await db.setPlans.where('programId').equals(programId).toArray());
    const t = now();
    for (const ex of full.exercises) {
      const logs = full.logs.filter((l) => l.exerciseId === ex.id);
      const r = generatePlans({
        exercise: ex,
        programWeeks: program.weeks,
        plans: allPlans.filter((p) => p.exerciseId === ex.id),
        logs,
        frozenWeeks: frozenWeeksFor(ex.id, logs, full.currentWeek),
        currentWeek: full.currentWeek,
      });
      // Removes first: a slot can be removed and re-created in one pass, and both share its id.
      for (const id of r.remove) await db.setPlans.update(id, { deletedAt: t, updatedAt: t });
      for (const d of r.create) {
        // A removed set keeps its soft-deleted record. Reuse the slot's id (put revives it) unless
        // that record still holds logs: then it stays archived and the new set gets its own id.
        const slot = planIdFor(ex.id, d.week, d.setNumber);
        const old = await db.setPlans.get(slot);
        const archived = old !== undefined && (await db.setLogs.where('setPlanId').equals(slot).filter((l) => l.deletedAt === undefined).count()) > 0;
        await db.setPlans.put({ ...d, id: archived ? newId() : slot, programId, exerciseId: ex.id, createdAt: t, updatedAt: t });
      }
      for (const u of r.update) {
        await db.setPlans.update(u.id, { goalWeight: u.goals.goalWeight, goalReps: u.goals.goalReps, goalTime: u.goals.goalTime, updatedAt: t });
      }
    }
  });
}

// ---------- programs ----------

// ---------- program states: active, up next, inactive, ended ----------

/** The program as screens read it: `endedAt` follows its state (see effectiveState). Never written back. */
function withState(p: Program, s: ProgramState | undefined): Program {
  const e = effectiveState(p, s);
  return { ...p, endedAt: e.status === 'ended' ? e.endedAt : undefined };
}

export type { ProgramEntry };

/** Every program in this space with its own state, conflicts unresolved: what transitions start from. */
async function rawEntries(): Promise<ProgramEntry[]> {
  const [programs, states] = await Promise.all([db.programs.toArray(), db.programStates.toArray()]);
  return entriesOf(programs, states).map((e) => ({ ...e, program: withState(e.program, e.state) }));
}

/** Programs in this space (not templates, drafts or deleted ones), with where they stand (see resolved). */
export async function listPrograms(): Promise<ProgramEntry[]> {
  return resolved(await rawEntries());
}

/** The active programs, at most one per type, in type order (see lineup). */
export async function getActivePrograms(): Promise<ProgramEntry[]> {
  return activeOf(await listPrograms());
}

export { activeOf };

/** The active program of a type; without one, the most recently started of any type. */
export async function getActiveProgramId(type?: ProgramType): Promise<ID | undefined> {
  const active = await getActivePrograms();
  return (type ? active.find((e) => programType(e.program) === type) : [...active].sort((a, b) => b.stateAt - a.stateAt)[0])?.program.id;
}

/** Works out `action` from this space's programs and writes the states it gives. */
async function apply(action: ProgramAction): Promise<Transition> {
  return tx(async () => {
    const t = transition(await rawEntries(), action);
    const at = now();
    for (const w of t.writes) {
      const old = await db.programStates.get(w.programId);
      await db.programStates.put({ id: w.programId, programId: w.programId, ...w.state, createdAt: old?.createdAt ?? at, updatedAt: at });
    }
    return t;
  });
}

/**
 * Makes a program the active one of its type. The one it replaces becomes inactive (not ended:
 * it can be picked up again). Active programs of other types are untouched.
 */
export async function setActiveProgram(id: ID): Promise<void> {
  await apply({ kind: 'makeCurrent', id });
}

/** Changes a program's type. If it's active, it stays active and replaces whatever was active in the new type. */
export async function setProgramType(id: ID, type: ProgramType): Promise<void> {
  await tx(async () => {
    await apply({ kind: 'changeType', id, type });
    await db.programs.update(id, { type, updatedAt: now() });
  });
}

/** Queues a program to start when the active one of its type ends. Whatever was queued there before becomes inactive. */
export async function queueNext(id: ID): Promise<void> {
  await apply({ kind: 'queue', id });
}

/** Takes a program out of the way: not active, not queued, not ended. */
export async function setInactive(id: ID): Promise<void> {
  await apply({ kind: 'unqueue', id });
}

/** Finishes a program: it stops changing. Whatever was queued after it becomes active. Returns that one, if any. */
export async function endProgram(id: ID): Promise<ID | undefined> {
  return (await apply({ kind: 'end', id, at: now() })).started?.id;
}

/** Opens an ended program again: active if nothing else of its type is, otherwise inactive. */
export async function reopenProgram(id: ID): Promise<void> {
  await tx(async () => {
    await apply({ kind: 'reopen', id });
    await regenerate(id);
  });
}

/**
 * Repeats a program for `cycles` more cycles: the length it had when cycles were first added,
 * with the last cycle's per-week set counts carried on. Goals keep progressing from what's logged.
 */
export async function addCycles(programId: ID, cycles: number): Promise<void> {
  await tx(async () => {
    const p = await mustLoad(programId);
    const cycle = p.program.cycleWeeks ?? p.program.weeks;
    const from = p.program.weeks;
    const to = from + Math.round(cycles) * cycle;
    if (cycles < 1 || to > LIMITS.weeks) throw new Error(`a program can have at most ${LIMITS.weeks} weeks`);
    const t = now();
    for (const ex of p.exercises) {
      const counts = { ...ex.weekSetCounts };
      for (let w = from + 1; w <= to; w++) if (counts[w - cycle] !== undefined) counts[w] = counts[w - cycle]!;
      if (Object.keys(counts).length !== Object.keys(ex.weekSetCounts).length) await db.exercises.update(ex.id, { weekSetCounts: counts, updatedAt: t });
    }
    await db.programs.update(programId, { weeks: to, cycleWeeks: cycle, updatedAt: t });
    await regenerate(programId);
  });
}

/**
 * Before states were synced, the active program was a setting on each phone. Turn it into this
 * space's active program once (unless one is already active), then forget it.
 */
export async function migrateActiveSetting(): Promise<void> {
  const id = await getSetting(ACTIVE_PROGRAM);
  if (!id) return;
  await tx(async () => {
    const entry = (await listPrograms()).find((e) => e.program.id === id);
    if (entry && entry.status !== 'ended' && !(await getActiveProgramId(programType(entry.program)))) await setActiveProgram(id);
    await db.settings.delete(ACTIVE_PROGRAM);
  });
}

export async function createProgram(input: { name: string; weeks: number; isTemplate: boolean; notes?: string; draft?: boolean; type?: ProgramType }): Promise<ID> {
  const t = now();
  const id = newId();
  const weeks = Math.min(LIMITS.weeks, Math.max(1, Math.round(input.weeks)));
  await db.programs.add({
    id,
    createdAt: t,
    updatedAt: t,
    name: input.name.slice(0, LIMITS.name),
    weeks,
    isTemplate: input.isTemplate,
    notes: input.notes ?? '',
    ...(input.draft ? { draft: true } : {}),
    ...(input.type && input.type !== 'strength' ? { type: input.type } : {}),
  });
  return id;
}

/**
 * Creates a draft program for real: it joins the program lists and, with `makeActive`, becomes
 * the program the workout tab follows.
 */
export async function finishDraft(id: ID, makeActive: boolean): Promise<void> {
  await tx(async () => {
    const p = await db.programs.get(id);
    if (!p || p.deletedAt !== undefined || !p.draft) throw new Error('that program is no longer being set up');
    await db.programs.update(id, { draft: undefined, updatedAt: now() });
    if (makeActive) await setActiveProgram(id);
  });
}

/** Programs still being set up in this space, newest first. */
export async function listDrafts(): Promise<Program[]> {
  return (await db.programs.toArray()).filter((p) => p.draft && p.deletedAt === undefined).sort((a, b) => b.updatedAt - a.updatedAt);
}

/** Saved templates (see GLOSSARY.md): programs kept in this space to start new ones from. Drafts and deleted programs aren't. */
export async function listSavedTemplates(): Promise<Program[]> {
  return (await db.programs.toArray()).filter((p) => p.isTemplate && !p.draft && p.deletedAt === undefined);
}

export async function updateProgram(id: ID, patch: Partial<Pick<Program, 'name' | 'notes'>>): Promise<void> {
  await db.programs.update(id, { ...patch, updatedAt: now() });
}

/** Sets a program's library tags (cleaned; none removes them). */
export async function setProgramTags(id: ID, list: readonly string[]): Promise<void> {
  const tags = cleanTags(list);
  await db.programs.update(id, { tags: tags.length ? tags : undefined, updatedAt: now() });
}

/** Adds or removes one tag, from the stored tags (so quick taps in a row never undo each other). */
export async function toggleProgramTag(id: ID, tag: string, on: boolean): Promise<void> {
  await tx(async () => {
    const tags = (await db.programs.get(id))?.tags ?? [];
    await setProgramTags(id, on ? [...tags, tag] : tags.filter((t) => t !== tag));
  });
}

/** Whether deleting a program would hide training: it has a finished workout or a done set. */
export async function programHasTraining(id: ID): Promise<boolean> {
  const workouts = await db.workouts.where('programId').equals(id).filter((w) => w.deletedAt === undefined).count();
  if (workouts > 0) return true;
  return (await db.setLogs.where('programId').equals(id).filter((l) => l.deletedAt === undefined && l.done).count()) > 0;
}

export async function deleteProgram(id: ID): Promise<void> {
  await tx(async () => {
    await db.programs.update(id, { deletedAt: now(), updatedAt: now() });
  });
}

/** How long a deleted program stays listed under recently deleted. Nothing is erased after it. */
export const RECENTLY_DELETED_DAYS = 30;
const RECENTLY_DELETED_MS = RECENTLY_DELETED_DAYS * 24 * 3600_000;

/**
 * Programs deleted in this space in the last 30 days that had training (see programHasTraining),
 * most recently deleted first. Templates and drafts aren't listed.
 */
export async function listRecentlyDeleted(at: number = now()): Promise<Program[]> {
  const deleted = (await db.programs.toArray()).filter(
    (p) => p.deletedAt !== undefined && at - p.deletedAt < RECENTLY_DELETED_MS && !p.isTemplate && !p.draft,
  );
  const trained = await Promise.all(deleted.map((p) => programHasTraining(p.id)));
  return deleted.filter((_, i) => trained[i]).sort((a, b) => b.deletedAt! - a.deletedAt!);
}

/**
 * Brings a deleted program back with its days, workouts and logs, which deleting never touched.
 * It goes back to where its state puts it, under its old name.
 */
export async function restoreProgram(id: ID): Promise<void> {
  await tx(async () => {
    const p = await db.programs.get(id);
    if (!p || p.deletedAt === undefined) return;
    await db.programs.update(id, { deletedAt: undefined, updatedAt: now() });
  });
}

export async function addWeek(programId: ID): Promise<void> {
  await tx(async () => {
    const p = await mustLoad(programId);
    const last = p.program.weeks;
    if (last >= LIMITS.weeks) throw new Error(`a program can have at most ${LIMITS.weeks} weeks`);
    const t = now();
    // Carry a non-default set count from the last week into the new one.
    for (const ex of p.exercises) {
      if (ex.weekSetCounts[last] !== undefined) {
        await db.exercises.update(ex.id, { weekSetCounts: { ...ex.weekSetCounts, [last + 1]: ex.weekSetCounts[last] }, updatedAt: t });
      }
    }
    await db.programs.update(programId, { weeks: last + 1, updatedAt: t });
    await regenerate(programId);
  });
}

/** Removes the last week. Logged sets in it are kept (archived), never deleted. */
export async function removeLastWeek(programId: ID): Promise<void> {
  await tx(async () => {
    const p = await mustLoad(programId);
    if (p.program.weeks <= 1) return;
    await db.programs.update(programId, { weeks: p.program.weeks - 1, updatedAt: now() });
    await regenerate(programId);
  });
}

export interface CopyOptions {
  name: string;
  isTemplate: boolean;
  /** Copy into a draft, to edit before creating it (see finishDraft). */
  draft?: boolean;
  weeks?: number;
  /** Start weight per source exercise id (e.g. recommendations from the last program). */
  startWeights?: Record<ID, number | undefined>;
}

/**
 * Copies days, exercises and goal overrides (not logs) into a new program, as of week 1.
 * Exercises that were swapped out are left behind and their replacements copied; one added
 * just for one workout is left behind too (see staysInCopy).
 */
export async function copyProgram(sourceId: ID, opts: CopyOptions): Promise<ID> {
  return tx(async () => {
    const src = await mustLoad(sourceId);
    const t = now();
    const id = await createProgram({
      name: opts.name,
      weeks: opts.weeks ?? src.program.weeks,
      isTemplate: opts.isTemplate,
      notes: src.program.notes,
      draft: opts.draft,
      type: src.program.type,
    });
    // A copy in the same library keeps its tags (assigning to a client is another path, and drops them).
    if (src.program.tags?.length) await db.programs.update(id, { tags: [...src.program.tags] });
    const dayMap = new Map<ID, ID>();
    for (const d of src.days) {
      const nid = newId();
      dayMap.set(d.id, nid);
      await db.days.add({ ...d, id: nid, programId: id, createdAt: t, updatedAt: t });
    }
    for (const ex of src.exercises) {
      const dayId = dayMap.get(ex.dayId);
      if (!dayId || !staysInCopy(ex)) continue;
      const nid = newId();
      const startWeight = opts.startWeights && ex.id in opts.startWeights ? opts.startWeights[ex.id] : ex.startWeight;
      // A swapped-in exercise, or one added partway through, runs from week 1 in the copy.
      await db.exercises.add({ ...ex, id: nid, programId: id, dayId, startWeight, weekSetCounts: countsForCopy(ex, src.exercises), activeFromWeek: 1, createdAt: t, updatedAt: t });
      // New start weights mean old per-set goals no longer apply.
      if (opts.startWeights) continue;
      const overrides = src.plans.filter((pl) => pl.exerciseId === ex.id && pl.override);
      for (const pl of overrides) {
        await db.setPlans.add({ ...pl, id: planIdFor(nid, pl.week, pl.setNumber), programId: id, exerciseId: nid, createdAt: t, updatedAt: t });
      }
    }
    await regenerate(id);
    return id;
  });
}


export interface ExerciseRecommendation {
  exercise: Exercise;
  /** The matching exercise in the finished program, if any. */
  matched?: Exercise;
  rec: Recommendation;
}

/**
 * Start-weight recommendations for every weighted exercise in `sourceId` (the structure the
 * next program will copy), based on what was logged in `finishedId`. Matched by exercise name.
 */
export async function recommendationsFor(sourceId: ID, finishedId: ID): Promise<ExerciseRecommendation[]> {
  const source = await mustLoad(sourceId);
  const finished = await mustLoad(finishedId);
  const byName = new Map<string, Exercise[]>();
  for (const e of [...finished.exercises, ...finished.archived]) {
    const k = normalizeName(e.name);
    byName.set(k, [...(byName.get(k) ?? []), e]);
  }
  const dayOrder = new Map(source.days.map((d) => [d.id, d.order]));
  return source.exercises
    .filter((e) => e.metric === 'weight_reps' && staysInCopy(e))
    .sort((a, b) => (dayOrder.get(a.dayId) ?? 0) - (dayOrder.get(b.dayId) ?? 0) || a.order - b.order)
    .map((exercise) => {
      const matches = byName.get(normalizeName(exercise.name)) ?? [];
      const ids = new Set(matches.map((m) => m.id));
      const sets: LoggedSet[] = finished.logs
        .filter((l) => ids.has(l.exerciseId))
        .map((l) => ({ week: l.week, weight: l.actualWeight, reps: l.actualReps, done: l.done }));
      const rec = recommendStartWeight(sets, parseRepRange(exercise.repRange), exercise.progression.increment);
      return { exercise, matched: matches[0], rec };
    });
}

// ---------- days ----------

export async function addDay(programId: ID, name: string, type: DayType): Promise<ID> {
  const days = live(await db.days.where('programId').equals(programId).toArray());
  const t = now();
  const id = newId();
  await db.days.add({ id, programId, name, type, order: Math.max(-1, ...days.map((d) => d.order)) + 1, createdAt: t, updatedAt: t });
  return id;
}

export async function updateDay(id: ID, patch: Partial<Pick<Day, 'name' | 'type' | 'notes'>>): Promise<void> {
  await db.days.update(id, { ...patch, updatedAt: now() });
}

export async function deleteDay(id: ID): Promise<void> {
  await db.days.update(id, { deletedAt: now(), updatedAt: now() });
}

export async function reorder(table: 'days' | 'exercises', ids: ID[]): Promise<void> {
  const t = now();
  await tx(async () => {
    for (const [order, id] of ids.entries()) await db[table].update(id, { order, updatedAt: t });
  });
}

// ---------- exercises ----------

/** Puts an exercise in a superset with the one after it on its day, or takes that link apart. */
export async function setSupersetWithNext(exerciseId: ID, link: boolean): Promise<void> {
  await tx(async () => {
    const ex = await db.exercises.get(exerciseId);
    if (!ex) return;
    const day = live(await db.exercises.where('dayId').equals(ex.dayId).toArray())
      .filter((e) => !e.replacedById)
      .sort((a, b) => a.order - b.order);
    const index = day.findIndex((e) => e.id === exerciseId);
    if (index < 0 || index === day.length - 1) return;
    const t = now();
    for (const [id, supersetId] of linkToNext(day, index, link, newId)) await db.exercises.update(id, { supersetId, updatedAt: t });
  });
}

export interface ExerciseInput {
  name: string;
  metric: Metric;
  repRange: string;
  defaultSets: number;
  startWeight?: number;
  progression: Progression;
  restSeconds: number;
  /** For the `interval` metric. */
  timer?: IntervalTimer;
  /** Unset: guessed from the name. */
  perSide?: PerSide;
  /** The bar it's loaded on. Unset: guessed from the name. */
  bar?: Bar;
  /** The trainer's notes on how to do it. */
  notes?: string;
}

/**
 * Adds an exercise to a day. By default it runs from the current week to the end of the program;
 * `weeks` narrows it (a one-off added during a workout is `{ from: w, until: w }`).
 */
export async function addExercise(dayId: ID, input: ExerciseInput, weeks: { from?: number; until?: number } = {}): Promise<ID> {
  return tx(async () => {
    const day = await db.days.get(dayId);
    if (!day) throw new Error('day not found');
    const siblings = live(await db.exercises.where('dayId').equals(dayId).toArray());
    const full = await mustLoad(day.programId);
    const t = now();
    const id = newId();
    await db.exercises.add({
      ...input,
      id,
      programId: day.programId,
      dayId,
      order: Math.max(-1, ...siblings.map((e) => e.order)) + 1,
      weekSetCounts: {},
      // Added mid-program: start at the current week so past weeks stay as they were.
      activeFromWeek: weeks.from ?? (full.program.isTemplate ? 1 : full.currentWeek),
      activeUntilWeek: weeks.until,
      createdAt: t,
      updatedAt: t,
    });
    await regenerate(day.programId);
    return id;
  });
}

/** Changing defaults regenerates current and future weeks. Changing set count clears per-week counts from now on. */
export async function updateExercise(id: ID, input: ExerciseInput): Promise<void> {
  await tx(async () => {
    const ex = await db.exercises.get(id);
    if (!ex) return;
    const full = await mustLoad(ex.programId);
    let weekSetCounts = ex.weekSetCounts;
    if (input.defaultSets !== ex.defaultSets) {
      weekSetCounts = Object.fromEntries(Object.entries(ex.weekSetCounts).filter(([w]) => Number(w) < full.currentWeek));
    }
    await db.exercises.update(id, { ...input, startWeight: input.startWeight, weekSetCounts, updatedAt: now() });
    await regenerate(ex.programId);
  });
}

/** Hides the exercise. Its plans and logs stay; restore brings it back. */
export async function archiveExercise(id: ID): Promise<void> {
  await db.exercises.update(id, { deletedAt: now(), updatedAt: now() });
}

export async function restoreExercise(id: ID): Promise<void> {
  await tx(async () => {
    const ex = await db.exercises.get(id);
    if (!ex) return;
    await db.exercises.update(id, { deletedAt: undefined, updatedAt: now() });
    await regenerate(ex.programId);
  });
}

/**
 * Replaces an exercise from the first unlogged week on. The old exercise keeps its history
 * (and name) for the weeks it was done; the new one takes its slot.
 */
export async function swapExercise(id: ID, newName: string, startWeight?: number): Promise<ID> {
  return tx(async () => {
    const ex = await db.exercises.get(id);
    if (!ex) throw new Error('exercise not found');
    if (ex.swapOf !== undefined) {
      // A replacement is one week of a quick swap: the program's slot belongs to the planned exercise.
      const planned = (await db.exercises.get(ex.swapOf))?.name ?? 'the planned exercise';
      throw new Error(`this stands in for ${planned} for one week; swap ${planned} instead`);
    }
    const full = await mustLoad(ex.programId);
    const loggedThisWeek = full.logs.some((l) => l.exerciseId === id && l.week === full.currentWeek);
    const swapWeek = Math.max(ex.activeFromWeek, full.currentWeek + (loggedThisWeek ? 1 : 0));
    const hasHistory = full.logs.some((l) => l.exerciseId === id);
    if (!hasHistory) {
      // A different exercise: what's per side is guessed afresh from its name, and the old one's notes don't apply.
      await db.exercises.update(id, { name: newName, startWeight, perSide: undefined, bar: undefined, notes: undefined, updatedAt: now() });
      await regenerate(ex.programId);
      return id;
    }
    if (swapWeek > full.program.weeks) throw new Error('no weeks left to swap into');
    const t = now();
    const nid = newId();
    await db.exercises.add({ ...ex, id: nid, name: newName, startWeight, perSide: undefined, bar: undefined, notes: undefined, activeFromWeek: swapWeek, activeUntilWeek: ex.activeUntilWeek, replacedById: undefined, createdAt: t, updatedAt: t });
    await db.exercises.update(id, { activeUntilWeek: swapWeek - 1, replacedById: nid, updatedAt: t });
    await regenerate(ex.programId);
    return nid;
  });
}

// ---------- quick swap: another exercise for today (see domain/swap.ts) ----------

/**
 * Does this week's open sets of an exercise as `name` instead, this week only. Sets already
 * logged stay where they are. A replacement with nothing logged is just renamed. Returns the
 * exercise to log now.
 */
export async function swapForToday(exerciseId: ID, week: number, name: string, startWeight?: number): Promise<ID> {
  return tx(async () => {
    const ex = await db.exercises.get(exerciseId);
    if (!ex || ex.deletedAt !== undefined) throw new Error('exercise not found');
    const full = await mustLoad(ex.programId);
    if (full.program.endedAt !== undefined) throw new Error('this program has ended');
    if (week < full.currentWeek) throw new Error('only this week or later can be swapped');
    const logged = new Set(full.logs.filter((l) => l.exerciseId === ex.id).map((l) => l.setPlanId));
    const plans = full.plans.filter((p) => p.exerciseId === ex.id && p.week === week);
    const open = plans.filter((p) => !logged.has(p.id));
    const t = now();
    if (ex.swapOf && open.length === plans.length) {
      // Nothing done on it yet: it just becomes the other exercise.
      await db.exercises.update(ex.id, { name: name.trim(), startWeight: ex.metric === 'weight_reps' ? startWeight : undefined, perSide: undefined, bar: undefined, notes: undefined, updatedAt: t });
      await regenerate(ex.programId);
      return ex.id;
    }
    const nid = newId();
    await db.exercises.add({ ...todaySwap(ex, week, open.length, name, startWeight), id: nid, createdAt: t, updatedAt: t });
    await db.exercises.update(ex.id, { weekSetCounts: withWeekCount(ex, week, plans.length - open.length), updatedAt: t });
    // Its open sets go, wherever they are among the logged ones.
    for (const p of open) await db.setPlans.update(p.id, { deletedAt: t, updatedAt: t });
    await regenerate(ex.programId);
    return nid;
  });
}

/** Gives a replacement's sets back to the exercise it took them from (before it's deleted). */
async function giveBack(replacement: Exercise, t: number): Promise<void> {
  const siblings = live(await db.exercises.where('dayId').equals(replacement.dayId).toArray());
  const giver = giverOf(replacement, siblings);
  if (giver) await db.exercises.update(giver.id, { weekSetCounts: countsGivenBack(giver, replacement), updatedAt: t });
}

/** Undoes a quick swap with nothing logged on it yet: the planned exercise gets its sets back. */
export async function unswap(replacementId: ID): Promise<ID | undefined> {
  return tx(async () => {
    const r = await db.exercises.get(replacementId);
    if (!r || r.deletedAt !== undefined || !r.swapOf) return undefined;
    if ((await db.setLogs.where('exerciseId').equals(r.id).filter((l) => l.deletedAt === undefined).count()) > 0) throw new Error('sets are logged on it');
    const t = now();
    const siblings = live(await db.exercises.where('dayId').equals(r.dayId).toArray());
    const giver = giverOf(r, siblings);
    await giveBack(r, t);
    await db.exercises.update(r.id, { deletedAt: t, updatedAt: t });
    await regenerate(r.programId);
    return giver?.id;
  });
}

/** For a discarded workout: replacements made in it give their sets back, latest first. */
export async function giveBackSwaps(replacements: Exercise[], t: number): Promise<void> {
  for (const r of [...replacements].filter((e) => e.swapOf).sort((a, b) => b.order - a.order)) {
    const fresh = await db.exercises.get(r.id);
    if (fresh) await giveBack(fresh, t);
  }
}

export type Scope = 'week' | 'future';

export async function changeSetCount(exerciseId: ID, week: number, delta: number, scope: Scope): Promise<void> {
  await tx(async () => {
    const ex = await db.exercises.get(exerciseId);
    if (!ex) return;
    const program = await db.programs.get(ex.programId);
    if (!program) return;
    const counts: Record<number, number> = { ...ex.weekSetCounts };
    const last = scope === 'week' ? week : program.weeks;
    for (let w = week; w <= last; w++) counts[w] = Math.min(LIMITS.sets, Math.max(0, setCountForWeek(ex, w) + delta));
    for (const [w, c] of Object.entries(counts)) if (c === ex.defaultSets) delete counts[Number(w)];
    await db.exercises.update(exerciseId, { weekSetCounts: counts, updatedAt: now() });
    await regenerate(ex.programId);
  });
}

/**
 * Removes one specific set. Its logs (if any) are kept: the plan is soft-deleted (archived),
 * so undo or a restore brings both back.
 */
export async function removeSet(planId: ID, scope: Scope): Promise<void> {
  await tx(async () => {
    const plan = await db.setPlans.get(planId);
    if (!plan) return;
    const hasLog = live(await db.setLogs.where('setPlanId').equals(planId).toArray()).length > 0;
    if (hasLog) await db.setPlans.update(planId, { deletedAt: now(), updatedAt: now() });
    await changeSetCount(plan.exerciseId, plan.week, -1, scope);
  });
}

// ---------- goals ----------

export async function setGoalOverride(planId: ID, values: GoalValues, scope: Scope): Promise<void> {
  await tx(async () => {
    const plan = await db.setPlans.get(planId);
    if (!plan) return;
    const t = now();
    await db.setPlans.update(planId, { override: { ...values, propagate: scope === 'future' }, updatedAt: t });
    if (scope === 'future') {
      // Later overrides on this set would block the new value from flowing forward.
      const logged = new Set((await db.setLogs.where('exerciseId').equals(plan.exerciseId).toArray()).filter((l) => !l.deletedAt).map((l) => l.setPlanId));
      const later = live(await db.setPlans.where('exerciseId').equals(plan.exerciseId).toArray()).filter(
        (p) => p.setNumber === plan.setNumber && p.week > plan.week && p.override && !logged.has(p.id),
      );
      for (const p of later) await db.setPlans.update(p.id, { override: undefined, updatedAt: t });
    }
    await regenerate(plan.programId);
  });
}

export async function clearGoalOverride(planId: ID): Promise<void> {
  await tx(async () => {
    const plan = await db.setPlans.get(planId);
    if (!plan) return;
    await db.setPlans.update(planId, { override: undefined, updatedAt: now() });
    await regenerate(plan.programId);
  });
}

// ---------- logging ----------

export type { Actuals };

export async function logSet(planId: ID, actual: Actuals, done = true): Promise<void> {
  await tx(async () => {
    const plan = await db.setPlans.get(planId);
    if (!plan) return;
    const t = now();
    const existing = latestPerPlan(live(await db.setLogs.where('setPlanId').equals(planId).toArray()))[0];
    const fields = { actualWeight: actual.weight, actualReps: actual.reps, actualTime: actual.time, actualRounds: actual.rounds, done, updatedAt: t };
    if (existing) {
      await db.setLogs.update(existing.id, fields);
    } else {
      const log: SetLog = { id: newId(), programId: plan.programId, exerciseId: plan.exerciseId, setPlanId: planId, week: plan.week, date: t, createdAt: t, ...fields };
      await db.setLogs.add(log);
    }
    await regenerate(plan.programId);
  });
}

export async function clearLog(planId: ID): Promise<void> {
  await tx(async () => {
    const plan = await db.setPlans.get(planId);
    if (!plan) return;
    const t = now();
    for (const l of live(await db.setLogs.where('setPlanId').equals(planId).toArray())) {
      await db.setLogs.update(l.id, { deletedAt: t, updatedAt: t });
    }
    await regenerate(plan.programId);
  });
}

/** Marks every unlogged set of a day/week as skipped, so the day counts as finished. */
export async function finishDay(programId: ID, dayId: ID, week: number): Promise<void> {
  await tx(async () => {
    const full = await mustLoad(programId);
    const exIds = new Set(full.exercises.filter((e) => e.dayId === dayId).map((e) => e.id));
    const logged = new Set(full.logs.map((l) => l.setPlanId));
    const t = now();
    const rows: SetPlan[] = full.plans.filter((p) => p.week === week && exIds.has(p.exerciseId) && !logged.has(p.id));
    for (const p of rows) {
      await db.setLogs.add({ id: newId(), programId, exerciseId: p.exerciseId, setPlanId: p.id, week, date: t, createdAt: t, updatedAt: t, done: false });
    }
    await regenerate(programId);
  });
}

/** Most recent logged weight for an exercise name in a program (for prefilling sets with no goal weight). */
export function lastWeightFor(full: FullProgram, exerciseId: ID): number | undefined {
  const logs = full.logs.filter((l) => l.exerciseId === exerciseId && l.done && l.actualWeight !== undefined);
  logs.sort((a, b) => b.date - a.date);
  return logs[0]?.actualWeight;
}
