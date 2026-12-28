import { useState } from 'react';
import type { GoalChoice, GoalConflict, GoalSide } from '../../db/restoredGoals';
import { effectiveGoal } from '../../domain/goals';
import { SIDE, type PerSide } from '../../domain/perSide';
import type { GoalValues, SetPlan, Unit } from '../../domain/types';
import { Button } from './ui';

function values({ weight, reps, time }: GoalValues, perSide: PerSide, unit?: Unit) {
  const amount = perSide.amount ? SIDE : '';
  return [weight != null && `${weight} ${unit ?? 'unknown unit'}${perSide.weight ? SIDE : ''}`,
    reps != null && `${reps} reps${amount}`, time != null && `${time} sec${amount}`]
    .filter(Boolean).join(' · ') || 'no target';
}

function goal(plan: SetPlan, perSide: PerSide, unit?: Unit, manualOnly?: boolean) {
  if (manualOnly) {
    if (!plan.override) return 'use automatic progression';
    const scope = plan.override.propagate ? 'continues into later weeks' : 'this week only';
    return 'manual ' + values(plan.override, perSide, unit) + ' (' + scope + ')';
  }
  const effective = values(effectiveGoal(plan), perSide, unit);
  if (!plan.override) return effective + ' (generated)';
  const base = values({ weight: plan.goalWeight, reps: plan.goalReps, time: plan.goalTime }, perSide, unit);
  return `${effective} (manual ${values(plan.override, perSide, unit)}, ${plan.override.propagate ? 'continues into later weeks' : 'this week only'} · base ${base})`;
}

/** What can be done about a review that picking sides can't settle: only what this sheet or the app really has. */
function Blocked({ review, source }: { review: GoalConflict; source: 'backup' | 'server' }) {
  if (review.ordinary) return <p>both goals are still saved. check the exercise details on both devices, then try sync again.</p>;
  if (source === 'backup') return <p>nothing from the file was restored. cancel keeps everything here as it is.</p>;
  if (review.copies.length === 0) {
    return (
      <p>
        you can't add programs here, so this device's version can't be saved beside it. to keep it, open its program's options on the workout tab and
        export it. then sign out and back in to get the server's version. changes that haven't synced and aren't in a file you exported are lost
        when you sign out. you can import the file into your own programs.
      </p>
    );
  }
  return (
    <>
      <p>
        you can keep both copies. this device's version, with its goals, logged sets, workouts and notes, is saved as{' '}
        {review.copies.map((name) => `“${name}”`).join(' and ')}, separate from your current program. the original takes the server's version, and sync carries on.
      </p>
      <p className="text-sm text-dim">training that's in both counts once in your calendar and progress. cancel decides nothing: sync stays paused until you choose.</p>
    </>
  );
}

export function GoalReview({ review, source, busy, onCancel, onConfirm }: {
  review: GoalConflict;
  source: 'backup' | 'server';
  busy: boolean;
  onCancel: () => void;
  onConfirm: (sides: GoalChoice) => void;
}) {
  const [choices, setChoices] = useState<GoalSide[]>([]);
  const ready = review.groups.every((_, i) => choices[i] !== undefined);
  const open = review.groups.some(group => group.manualOnly);
  const client = review.ordinary === 'client';
  return (
    <>
      <p>{open ? 'we can’t tell which goal was changed last.' : 'these goals differ for a week you trained.'}{!review.blocked && ` your choice changes goals only.
        if two results exist for the same set, the workout shows the newer one.`}</p>
      {!review.blocked && review.ordinary && <p>{client
        ? 'only your trainer can change this goal. use their current goal here, or cancel to keep both choices and ask them to check it.'
        : 'choose a goal for this set. confirming saves that choice as a new edit and resumes sync. your logged sets stay the same.'}</p>}
      {!review.blocked && !review.ordinary && <>
        <p>choose one version for each exercise and week.</p>
        <p className="text-sm text-dim">
          keeping this device saves a new edit. using the {source} replaces the listed goals here. later open weeks may change.
          {source === 'backup' ? ' confirming also restores the other records in the preview.' : ' confirming resumes sync and sends local edits.'}
        </p>
      </>}
      {review.blocked && <p role="alert" className="text-bad">{review.blocked}</p>}
      {review.blocked && <Blocked review={review} source={source} />}
      {review.groups.map((group, i) => (
        <fieldset key={i} disabled={busy || !!review.blocked} className="flex flex-col gap-2">
          <legend className="mb-2 font-semibold">{group.program} · {group.exercise} · week {group.week} · {group.location}</legend>
          {group.manualOnly && !review.blocked && <p>choose the manual goal for this week. your logged sets still determine automatic progression.</p>}
          {(['local', 'incoming'] as const).map(side => (
            <label key={side} className="flex items-start gap-3 rounded-xl border border-line p-3">
              {!review.blocked && !(client && side === 'local') && <input type="radio" className="mt-1 h-5 w-5 shrink-0" name={`goals-${i}`} checked={choices[i] === side}
                onChange={() => {
                  const next = [...choices];
                  next[i] = side;
                  setChoices(next);
                }} />}
              <span>
                <span className="block font-semibold">{review.blocked ? (side === 'local' ? 'this device' : source) :
                  client ? (side === 'local' ? 'this device' : 'use trainer’s goal') : side === 'local' ? 'keep this device' : `use ${source}`}</span>
                <span className="sr-only">{group.exercise} · {group.location} · week {group.week}</span>
                {group.sets.map(pair => (
                  <span className="block text-sm" key={pair.local.id}>set {pair.local.setNumber} · {side === 'local'
                    ? goal(pair.local, group.localSide, group.unit, group.manualOnly && !review.blocked)
                    : goal(pair.incoming, group.incomingSide, group.incomingUnit, group.manualOnly && !review.blocked)}</span>
                ))}
              </span>
            </label>
          ))}
        </fieldset>
      ))}
      {!review.blocked && (
        <Button variant="primary" size="lg" disabled={busy || !ready} onClick={() => onConfirm(choices)}>
          {source === 'backup' ? 'confirm choices and restore' : 'confirm choices and sync'}
        </Button>
      )}
      {review.blocked && review.copies.length > 0 && (
        <Button variant="primary" size="lg" disabled={busy} onClick={() => {
          if (window.confirm('keep both copies and sync? the original programs will use the server’s version. this device’s goals, sets, workouts and notes will sync as separate copies.')) {
            onConfirm('copy');
          }
        }}>
          keep both copies and sync
        </Button>
      )}
      <Button disabled={busy} onClick={onCancel}>cancel</Button>
    </>
  );
}
