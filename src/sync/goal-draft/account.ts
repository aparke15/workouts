import { spaceIdentity, type LiftDB } from '../../db/db';
import { GoalConflict, type GoalGroup } from '../../db/restoredGoals';
import { isExerciseInWeek, setCountForWeek } from '../../domain/goals';
import { perSideOf } from '../../domain/perSide';
import type { BaseRecord, SetPlan } from '../../domain/types';
import { same } from '../replicator';
import { recoverKeptPlan } from '../spaceLifecycle';
import type { SpaceProtocol } from '../spaceProtocol';
import { ReviewNeeded, type Pair } from './choice';
import { syncGoals } from './ordinary';
import { UpdateRequired, type GoalRemote } from './protocol';

// A restored account gets fresh copies of the exercise and its parents.
// Keep the original meaning of a weight alongside an unsent goal so we
// never silently reinterpret e.g. lb as kg during the intervening switch.
export async function captureGoalSource(d: LiftDB, row: BaseRecord) {
  const slot = row as SetPlan;
  const e = await d.exercises.get(slot.exerciseId);
  const p = await d.programs.get(slot.programId);
  const day = e && await d.days.get(e.dayId);
  if (!p || !day || !e || [p, day, e].some(r => r.deletedAt != null) || e.programId !== p.id ||
      day.programId !== p.id || !isExerciseInWeek(e, slot.week, p.weeks) ||
      setCountForWeek(e, slot.week) < slot.setNumber) return;
  return {
    program: p.createdAt, day: day.id, dayCreated: day.createdAt, exercise: e.createdAt,
    name: e.name, metric: e.metric, unit: e.progression.unit, sides: perSideOf(e),
    sets: setCountForWeek(e, slot.week),
  };
}

// A missing or older marker must never borrow the current exercise's
// units. These labels explain a blocked comparison and cannot approve it.
function savedLabels(source: unknown): Pick<GoalGroup, 'unit' | 'localSide'> {
  if (!source || typeof source !== 'object') return { localSide: {} };
  const unit = 'unit' in source && (source.unit === 'lb' || source.unit === 'kg') ? source.unit : undefined;
  const sides = 'sides' in source && source.sides;
  const localSide: GoalGroup['localSide'] = {};
  if (sides && typeof sides === 'object') {
    if ('weight' in sides && sides.weight === true) localSide.weight = true;
    if ('amount' in sides && sides.amount === true) localSide.amount = true;
  }
  return { unit, localSide };
}

// A returning owner can have unsent data set aside before an account
// switch. Never discard a disputed push, log the choices or show them in
// a different space. This map is created afresh for every signed-in run.
export function goalSpaces(remote: (space: string) => GoalRemote): Required<SpaceProtocol> {
  const held = new Map<string, Pair>();
  return {
    remote,
    onKeptFailure(space, error) {
      if (error instanceof UpdateRequired) throw error;
      if (!(error instanceof ReviewNeeded)) return false;
      held.set(space, error.pair);
      return true;
    },
    async sync(d, id, options) {
      const target = remote(id);
      const destination = options.destination ?? (await spaceIdentity(d)).token;
      await syncGoals(d, target, options);
      const pair = held.get(id);
      if (pair) {
        await recoverKeptPlan(d, target.account, id, destination, pair.local, pair.remote, target.checkAccount, async saved => {
          const current = await captureGoalSource(d, pair.local);
          if (current && same(current, saved)) return;
          const exercise = await d.exercises.get(pair.local.exerciseId);
          const client = (await spaceIdentity(d)).role === 'client';
          throw new GoalConflict([{
            program: (await d.programs.get(pair.local.programId))?.name ?? 'unknown program',
            exercise: exercise?.name ?? 'unknown exercise', location: 'saved before switching accounts',
            week: pair.local.week, manualOnly: true, ...savedLabels(saved), incomingSide: current?.sides ?? {},
            incomingUnit: current?.unit, sets: [{ local: pair.local, incoming: pair.remote }],
          }], 'the original exercise or unit could not be verified. both goals have been kept.', [], false,
          client ? 'client' : 'owner');
        });
        held.delete(id);
        // A new comparison requires its own answer, even when this run
        // started by finishing a different review.
        await syncGoals(d, target, { ...options, destination, resolution: undefined });
      }
      if (held.size) throw new Error('a saved goal needs review in another space. open that space and sync again.');
    },
  };
}
