import { SpaceChanged, spaceIdentity, stagesPages, withoutSyncMark, type LiftDB } from '../../db/db';
import { GoalConflict, type GoalResolution } from '../../db/restoredGoals';
import { isExerciseInWeek, setCountForWeek } from '../../domain/goals';
import { perSideOf } from '../../domain/perSide';
import { isValidRecord } from '../../domain/validate';
import { beginSpaceLoad, syncSpace, type SpaceSyncOptions } from '../engine';
import { same } from '../replicator';
import { withChoice, type Review } from './choice';
import { finishFirst } from './first-load';
import { ReviewChanged, type Context, type GoalRemote } from './protocol';
import { check, resolveBatch, sync } from './replica';

// A comparison is a view, never authorization. Keep a separate immutable
// receipt and re-read the store inside both the send and reply transactions.
interface Ticket {
  db: LiftDB;
  pair: Review;
  context: Context;
  snapshot: Awaited<ReturnType<typeof localContext>>;
}
const receipts = new WeakMap<GoalConflict, Ticket>();

async function localContext(d: LiftDB, remote: GoalRemote, pair: Review) {
  const { local } = pair;
  await check(d, remote, pair.destination);
  const plan = await d.recordTable('setPlans').get(local.id);
  if (!plan || !same(withoutSyncMark(plan), local)) throw new ReviewChanged();
  const program = await d.programs.get(local.programId);
  const exercise = await d.exercises.get(local.exerciseId);
  const day = exercise && await d.days.get(exercise.dayId);
  const logs = (await d.setLogs.where('exerciseId').equals(local.exerciseId).toArray())
    .filter(log => log.week === local.week);
  return { program, day, exercise, plan, logs };
}

function compatible({ pair: { local }, context, snapshot }: Ticket) {
  const { program: p, day: d, exercise: e } = snapshot;
  const { program, day, exercise, binding } = context;
  return p && d && e && program && day && exercise &&
    [p, d, e, program, day, exercise].every(row => row.deletedAt == null) &&
    [binding.program, binding.day, binding.exercise].every(n => Number.isSafeInteger(n) && n > 0) &&
    isValidRecord('programs', program) && isValidRecord('days', day) && isValidRecord('exercises', exercise) &&
    p.id === program.id && p.createdAt === program.createdAt &&
    d.id === day.id && d.createdAt === day.createdAt && d.programId === p.id && day.programId === p.id &&
    e.id === exercise.id && e.createdAt === exercise.createdAt && e.programId === p.id && exercise.programId === p.id &&
    exercise.dayId === d.id && exercise.name === e.name && exercise.metric === e.metric &&
    e.progression.unit === exercise.progression.unit && same(perSideOf(e), perSideOf(exercise)) &&
    isExerciseInWeek(e, local.week, p.weeks) && isExerciseInWeek(exercise, local.week, program.weeks) &&
    setCountForWeek(e, local.week) === setCountForWeek(exercise, local.week) &&
    local.setNumber <= setCountForWeek(e, local.week);
}

async function present(d: LiftDB, remote: GoalRemote, pair: Review, stale: boolean): Promise<never> {
  const context = await remote.context(pair.local.id);
  if (pair.rev !== context.rev || !same(pair.remote, context.plan)) throw new ReviewChanged();
  const snapshot = await d.syncWrite(async () => {
    if ((await spaceIdentity(d)).role !== context.binding.role) throw new SpaceChanged();
    return localContext(d, remote, pair);
  });
  const ticket = { db: d, pair, context, snapshot };
  const { program, day, exercise } = snapshot;
  const incoming = context.exercise && isValidRecord('exercises', context.exercise) &&
    context.exercise.deletedAt == null ? context.exercise : undefined;
  const blocked = compatible(ticket) ? undefined :
    'the exercise or its units changed. sync is paused so a goal won’t be applied to a different set.';
  const conflict = new GoalConflict([{
    program: program?.name ?? 'unknown program', exercise: exercise?.name ?? 'unknown exercise',
    location: day?.name ?? 'unknown day', week: pair.local.week, manualOnly: true,
    localSide: exercise && exercise.deletedAt == null ? perSideOf(exercise) : {},
    incomingSide: incoming ? perSideOf(incoming) : {},
    unit: exercise?.progression?.unit, incomingUnit: incoming?.progression?.unit,
    sets: [structuredClone({ local: pair.local, incoming: pair.remote })],
  }], blocked, [], stale, context.binding.role === 'client' ? 'client' : 'owner');
  if (!blocked) receipts.set(conflict, ticket);
  throw conflict;
}

async function answer(d: LiftDB, remote: GoalRemote, resolution: GoalResolution, settle: (id: string) => Promise<void>) {
  const { review, sides } = resolution;
  const ticket = receipts.get(review);
  if (!ticket || d !== ticket.db || sides === 'copy' || sides.length !== 1 ||
      (sides[0] !== 'local' && sides[0] !== 'incoming')) throw new ReviewChanged();
  const { pair, context, snapshot } = ticket;
  if (pair.account !== remote.account || pair.space !== remote.space) throw new SpaceChanged();
  const verify = async () => {
    if (!same(snapshot, await localContext(d, remote, pair))) throw new ReviewChanged();
  };
  if (context.binding.role === 'client') {
    // A client may explicitly accept their trainer's current value. They
    // never author a new manual timestamp on behalf of the trainer.
    if (sides[0] !== 'incoming') throw new ReviewChanged();
    const current = await remote.context(pair.local.id);
    if (!same(context, current)) throw new ReviewChanged();
    await d.syncWrite(async () => {
      await verify();
      const keepBase = snapshot.plan.dirty === 1 && pair.local.updatedAt >= pair.remote.updatedAt;
      const next = withChoice(keepBase ? pair.local : pair.remote, pair.remote);
      await d.recordTable('setPlans').put(same(next, pair.remote) ? next : { ...next, dirty: 1 });
    });
    await d.asSyncRun(async () => {
      await check(d, remote, pair.destination);
      await settle(pair.local.programId);
    });
  } else {
    await resolveBatch(d, remote, [{ ...pair, binding: context.binding, side: sides[0] === 'local' ? 'local' : 'remote' }],
      settle, verify);
  }
  receipts.delete(review);
}

// An ordinary review concerns one disputed slot. Other disputes follow on
// the next pass. No unreviewed goal is selected just to keep syncing.
export async function syncGoals(d: LiftDB, remote: GoalRemote, options: SpaceSyncOptions = {}) {
  const { space } = remote;
  const { resolution, writable } = options;
  const destination = options.destination ?? (await spaceIdentity(d)).token;
  const checkScope = async () => {
    remote.checkAccount();
    const shown = await spaceIdentity(d);
    if (shown.id !== space || shown.token !== destination) throw new SpaceChanged();
  };
  const settle = async (id: string) => {
    await checkScope();
    await options.settle?.({ changedPrograms: new Set([id]), pulled: 0, refused: 0, pushed: 0 });
  };
  await remote.compatible();
  await checkScope();
  const loading = await beginSpaceLoad(d, space, checkScope, await d.loadingNow());
  if (loading) {
    if (resolution?.review.ordinary) throw new ReviewChanged();
    // Without local programs the load is locked until it settles. No
    // conflicting local goals can exist in that case.
    if (!stagesPages(loading)) return syncSpace(d, remote, space, options);
    const pending = await finishFirst(d, remote, settle, resolution);
    if (pending) await present(d, remote, pending, false);
    return;
  }

  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      await checkScope();
      if (!attempt && resolution) await answer(d, remote, resolution, settle);
      const next = await sync(d, remote, settle, false, writable);
      if (next) await present(d, remote, next, attempt > 0);
      return;
    } catch (error) {
      if (!(error instanceof ReviewChanged) || attempt) throw error;
      // A local or remote edit invalidated the ticket. Fetch the current
      // pair exactly once, with no decisions carried over.
    }
  }
}
