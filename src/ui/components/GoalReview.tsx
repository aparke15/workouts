import { useState } from 'react';
import type { GoalConflict, GoalSide } from '../../db/restoredGoals';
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

function goal(plan: SetPlan, perSide: PerSide, unit?: Unit) {
  const effective = values(effectiveGoal(plan), perSide, unit);
  if (!plan.override) return effective + ' (generated)';
  const base = values({ weight: plan.goalWeight, reps: plan.goalReps, time: plan.goalTime }, perSide, unit);
  return `${effective} (manual ${values(plan.override, perSide, unit)}, ${plan.override.propagate ? 'continues into later weeks' : 'this week only'} · base ${base})`;
}

export function GoalReview({ review, source, busy, onCancel, onConfirm }: {
  review: GoalConflict;
  source: 'backup' | 'server';
  busy: boolean;
  onCancel: () => void;
  onConfirm: (sides: GoalSide[]) => void;
}) {
  const [choices, setChoices] = useState<GoalSide[]>([]);
  const ready = review.groups.every((_, i) => choices[i] !== undefined);
  return (
    <>
      <p>these goals differ for a week you trained. your choice changes goals only.
        if two results exist for the same set, the workout shows the newer one.</p>
      {!review.blocked && <>
        <p>choose one version for each exercise and week.</p>
        <p className="text-sm text-dim">
          keeping this device saves a new edit. using the {source} replaces the listed goals here. later open weeks may change.
          {source === 'backup' ? ' confirming also restores the other records in the preview.' : ' confirming resumes sync and sends local edits.'}
        </p>
      </>}
      {review.blocked && <p role="alert" className="text-bad">{review.blocked}</p>}
      {review.groups.map((group, i) => (
        <fieldset key={i} disabled={busy || !!review.blocked} className="flex flex-col gap-2">
          <legend className="mb-2 font-semibold">{group.program} · {group.exercise} · week {group.week} · {group.location}</legend>
          {(['local', 'incoming'] as const).map(side => (
            <label key={side} className="flex items-start gap-3 rounded-xl border border-line p-3">
              <input type="radio" className="mt-1 h-5 w-5 shrink-0" name={`goals-${i}`} checked={choices[i] === side}
                onChange={() => {
                  const next = [...choices];
                  next[i] = side;
                  setChoices(next);
                }} />
              <span>
                <span className="block font-semibold">{side === 'local' ? 'keep this device' : `use ${source}`}</span>
                <span className="sr-only">{group.exercise} · {group.location} · week {group.week}</span>
                {group.sets.map(pair => (
                  <span className="block text-sm" key={pair.local.id}>set {pair.local.setNumber} · {side === 'local'
                    ? goal(pair.local, group.localSide, group.unit)
                    : goal(pair.incoming, group.incomingSide, group.incomingUnit)}</span>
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
      <Button disabled={busy} onClick={onCancel}>cancel</Button>
    </>
  );
}
