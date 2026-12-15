import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { startWeightRecommendations, suggestedWeight } from '../../db/startWeights';
import { BUILTIN_TEMPLATES, createFromTemplate, progressionIn, type BuiltinTemplate } from '../../db/templates';
import { SIDE } from '../../domain/perSide';
import { liftsOf } from '../../domain/templateInfo';
import type { Unit } from '../../domain/types';
import { useCanEdit } from '../../sync/status';
import { Button, Empty, Header, NumberInput } from '../components/ui';
import { cx } from '../format';
import { run, useAccountSettings } from '../hooks';
import { go } from '../router';

/**
 * After picking a built-in program template: a start weight per lift, so its goals go up from week
 * 1. All optional. Nothing is created until "skip" or "next", so going back leaves no draft.
 */
export function StartWeights({ templateId, programName }: { templateId: string; programName?: string }) {
  const canEdit = useCanEdit();
  const unit = useAccountSettings()?.unit;
  const tpl = BUILTIN_TEMPLATES.find((t) => t.id === templateId);
  if (!canEdit || !tpl) {
    return (
      <>
        <Header title="start weights" back={{ name: 'new' }} />
        <div className="p-4">
          <Empty>{canEdit ? 'that template is gone.' : 'your trainer builds your programs.'}</Empty>
        </div>
      </>
    );
  }
  return unit ? <Weights key={tpl.id} tpl={tpl} name={programName?.trim() || tpl.name} unit={unit} /> : null;
}

function Weights({ tpl, name, unit }: { tpl: BuiltinTemplate; name: string; unit: Unit }) {
  const lifts = liftsOf(tpl).map((l) => ({ ...l, progression: progressionIn(l.progression, unit) }));
  const recs = useLiveQuery(() => startWeightRecommendations(lifts), [tpl.id, unit]);
  // What was typed, over what's recommended. A cleared field is there, and undefined.
  const [typed, setTyped] = useState<Record<string, number | undefined>>({});
  const [busy, setBusy] = useState(false);
  if (!recs) return null;
  const weight = (key: string) => (key in typed ? typed[key] : suggestedWeight(recs.get(key)));
  const create = (startWeights: Record<string, number | undefined>) => {
    setBusy(true);
    run(
      createFromTemplate(tpl, name, { draft: true, unit, startWeights })
        // In place of this screen: back from the editor shouldn't offer to make a second one.
        .then((programId) => go({ name: 'edit', programId }, true))
        .finally(() => setBusy(false)),
    );
  };
  return (
    <>
      <Header title="start weights" sub={name} back={{ name: 'new', templateId: tpl.id, programName: name }} />
      <main className="flex flex-col gap-3 p-4">
        <p className="text-dim">what you can lift for the reps shown, with one or two to spare. goals go up from here. leave any blank and it has no weight goal until you set one.</p>
        <ul className="flex flex-col gap-2">
          {lifts.map((l) => {
            const rec = recs.get(l.key);
            return (
              <li key={l.key} className="flex items-center gap-3 rounded-2xl border border-line bg-panel p-3">
                <div className="min-w-0 flex-1">
                  <div className="font-bold">{l.name}</div>
                  <div className="text-sm text-dim">
                    {l.repRange} reps · {l.days.join(' · ')}
                  </div>
                  <div className={cx('text-sm', rec?.kind === 'bump' ? 'text-hit' : 'text-dim')}>
                    {!rec || rec.kind === 'none' ? 'no history' : rec.kind === 'back_off' ? `last time, ${rec.lastWeek}: too heavy for ${l.repRange} reps` : rec.reason}
                  </div>
                </div>
                <NumberInput label={`${l.name} start weight`} className="h-12 w-20 shrink-0 text-lg" placeholder="blank" value={weight(l.key)} onChange={(v) => setTyped((t) => ({ ...t, [l.key]: v }))} />
                <span className="w-9 shrink-0 text-sm text-dim">
                  {unit}
                  {l.perSide.weight && SIDE}
                </span>
              </li>
            );
          })}
        </ul>
        <Button variant="primary" size="lg" disabled={busy} onClick={() => create(Object.fromEntries(lifts.map((l) => [l.key, weight(l.key)])))}>
          next: edit program
        </Button>
        <Button variant="ghost" disabled={busy} onClick={() => create({})}>
          skip, leave them all blank
        </Button>
      </main>
    </>
  );
}
