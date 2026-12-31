import { useState } from 'react';
import { parseRepRange } from '../../domain/repRange';
import type { LastSetType, Metric, ProgressionType, Unit } from '../../domain/types';
import { allowedLastSet, lastSetFor } from '../../domain/setTypes';
import { SET_TYPE_NAMES } from '../format';
import type { ExerciseInput } from '../../db/repo';
import { LIMITS } from '../../domain/validate';
import { defaultRange, restart } from '../../domain/library';
import { NameField, ShareToLibrary, contribute, defaultShare, useCanShare, useLibrary, type ShareChoice } from '../components/LibraryPicker';
import { cuesAsNotes } from '../../domain/howto';
import { fetchHowTo, howToEntry } from '../howto';
import { Button, Field, NumberInput, Segmented, inputCls } from '../components/ui';
import { TimerEditor } from '../components/TimerEditor';
import { describeTimer, isValidTimer, newBlock, single } from '../../domain/intervals';
import { perSideOf, type PerSide } from '../../domain/perSide';
import { BARS, BAR_LABELS, barOf, type Bar } from '../../domain/plates';
import { historyFor, quickFills, searchHistories } from '../../domain/history';
import { QuickFills, noteText, useHistories } from '../history';

/** A new exercise, in the account's unit. */
export const blankExercise = (unit: Unit = 'lb'): ExerciseInput => ({
  name: '',
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  startWeight: undefined,
  progression: { type: 'double_progression', increment: unit === 'kg' ? 2.5 : 5, unit },
  restSeconds: 90,
});

/** `offerShare`: a new exercise whose name isn't in the library can be added to the shared library. */
export function ExerciseForm({
  initial,
  submitLabel,
  onSubmit,
  offerShare = false,
}: {
  initial: ExerciseInput;
  submitLabel: string;
  onSubmit: (v: ExerciseInput) => void;
  offerShare?: boolean;
}) {
  const [v, setV] = useState<ExerciseInput>(initial);
  const [share, setShare] = useState<ShareChoice>(defaultShare);
  const library = useLibrary();
  const hasHowTo = v.metric !== 'interval' && howToEntry(v.name, library) !== undefined;
  // A new exercise's range, rest and progression follow what it is. One being edited keeps its own.
  const fresh = !initial.name;
  const pickMetric = (name: string, metric: Metric) =>
    setV((cur) => (fresh ? restart(cur, { name, metric }, library) : cur.metric === metric ? cur : { ...cur, metric, repRange: defaultRange(metric) }));
  const canShare = useCanShare(v.name) && offerShare;
  const range = parseRepRange(v.repRange);
  const interval = v.metric === 'interval';
  const rangeOk = interval || (range !== null && (v.metric === 'time' ? range.kind === 'seconds' : range.kind === 'reps'));
  const timerOk = !interval || isValidTimer(v.timer);
  const valid = v.name.trim() !== '' && v.name.length <= LIMITS.name && rangeOk && timerOk && v.defaultSets >= 0;
  const weighted = v.metric === 'weight_reps';
  const past = useHistories();
  const h = past && historyFor(past.histories, v.name, v.metric);
  const done = past && v.name.trim() && !h ? searchHistories(past.histories.values(), v.name, 3).map((x) => ({ name: x.name, metric: x.metric, note: noteText(x) })) : [];

  return (
    <>
      {/* Not a <label>: the suggestions are buttons of their own. */}
      <div className="flex flex-col gap-1">
        <span className="text-sm font-semibold uppercase tracking-wide text-dim">name</span>
        <NameField
          value={v.name}
          autoFocus={!initial.name}
          onChange={(name) => setV((cur) => (fresh ? restart(cur, { name }, library) : { ...cur, name }))}
          onPick={(e) => pickMetric(e.name, e.metric)}
          done={done}
          onPickDone={(d) => d.metric !== 'interval' && pickMetric(d.name, d.metric)}
        />
        {h && <span className="text-sm text-dim">↺ {noteText(h)}</span>}
      </div>
      <Field label="metric">
        <Segmented<Metric>
          label="metric"
          value={v.metric}
          onChange={(metric) =>
            setV({
              ...(fresh ? restart(v, { metric }, library) : { ...v, metric, repRange: metric === v.metric ? v.repRange : defaultRange(metric) }),
              // A last-set type the new metric doesn't allow is cleared.
              lastSet: lastSetFor(metric, v.lastSet),
              // A timer runs once a set; one set to start with.
              ...(metric === 'interval' && v.metric !== 'interval' ? { timer: v.timer ?? single(newBlock('tabata')), defaultSets: 1 } : {}),
            })
          }
          options={[
            { value: 'weight_reps', label: 'weight' },
            { value: 'reps_only', label: 'reps' },
            { value: 'time', label: 'time' },
            { value: 'interval', label: 'timer' },
          ]}
        />
      </Field>
      {interval && v.timer && (
        <Field label="timer">
          <span className="text-sm text-dim">each set runs this timer. tabata, EMOM and AMRAP log their result; several blocks log the time.</span>
          <TimerEditor value={v.timer} onChange={(timer) => setV({ ...v, timer })} />
        </Field>
      )}
      <div className="grid grid-cols-2 gap-3">
        <Field label="sets">
          <NumberInput label="sets" className="h-12 text-lg" value={v.defaultSets} onChange={(n) => setV({ ...v, defaultSets: Math.min(LIMITS.sets, Math.max(0, Math.round(n ?? 0))) })} />
        </Field>
        {!interval && (
          <Field label={v.metric === 'time' ? 'time range' : 'rep range'}>
            <input
              className={`${inputCls} ${rangeOk ? '' : 'border-bad'}`}
              value={v.repRange}
              onChange={(e) => setV({ ...v, repRange: e.target.value })}
              placeholder={v.metric === 'time' ? '30s-45s' : '8-12'}
            />
          </Field>
        )}
      </div>
      {!interval && <PerSideField value={v} onChange={(perSide) => setV({ ...v, perSide })} />}
      {weighted && <BarField value={v} onChange={(bar) => setV({ ...v, bar })} />}
      {weighted && (
        <div className="grid grid-cols-2 gap-3">
          <Field label={`start weight (${v.progression.unit})`}>
            <NumberInput label="start weight" className="h-12 text-lg" placeholder="none" value={v.startWeight} onChange={(startWeight) => setV({ ...v, startWeight })} />
          </Field>
          <Field label="unit">
            <Segmented<Unit>
              label="unit"
              value={v.progression.unit}
              onChange={(unit) => setV({ ...v, progression: { ...v.progression, unit } })}
              options={[
                { value: 'lb', label: 'lb' },
                { value: 'kg', label: 'kg' },
              ]}
            />
          </Field>
          {h && (
            <div className="col-span-2 -mt-1">
              <QuickFills label="start weight from history" fills={quickFills(h, v.progression.unit).filter((f) => f.weight !== undefined)} onPick={(f) => setV({ ...v, startWeight: f.weight })} />
            </div>
          )}
        </div>
      )}
      {weighted && (
        <Field label="progression">
          <Segmented<ProgressionType>
            label="progression"
            value={v.progression.type}
            onChange={(type) => setV({ ...v, progression: { ...v.progression, type } })}
            options={[
              { value: 'none', label: 'none' },
              { value: 'fixed_increment', label: 'weekly +' },
              { value: 'double_progression', label: 'double' },
            ]}
          />
        </Field>
      )}
      {weighted && v.progression.type !== 'none' && (
        <Field label={`increment (${v.progression.unit})`}>
          <NumberInput label="increment" className="h-12 text-lg" value={v.progression.increment} onChange={(n) => setV({ ...v, progression: { ...v.progression, increment: n ?? 0 } })} />
          <span className="text-sm text-dim">
            {v.progression.type === 'double_progression'
              ? 'adds weight next week when every set hits the top of the rep range.'
              : 'adds weight every week.'}
          </span>
        </Field>
      )}
      {!interval && <LastSetField value={v.lastSet} metric={v.metric} onChange={(lastSet) => setV({ ...v, lastSet })} />}
      <Field label="rest (seconds)">
        <NumberInput label="rest seconds" className="h-12 text-lg" value={v.restSeconds} onChange={(n) => setV({ ...v, restSeconds: Math.min(3600, Math.max(0, Math.round(n ?? 0))) })} />
      </Field>
      <Field label="notes">
        <textarea
          rows={3}
          maxLength={LIMITS.exerciseNote}
          className={`${inputCls} h-auto py-2`}
          placeholder="cues, setup, tempo… shown while logging it"
          value={v.notes ?? ''}
          onChange={(e) => setV({ ...v, notes: e.target.value })}
        />
      </Field>
      {hasHowTo && !v.notes?.trim() && (
        <Button
          variant="ghost"
          size="sm"
          className="-mt-2 self-start"
          onClick={() => {
            void fetchHowTo(v.name, library)
              .then((h) => {
                if (h) setV((cur) => (cur.notes?.trim() ? cur : { ...cur, notes: cuesAsNotes(h) }));
              })
              .catch(() => undefined);
          }}
        >
          use the how-to&apos;s cues
        </Button>
      )}
      {canShare && <ShareToLibrary value={share} onChange={setShare} />}
      <Button
        variant="primary"
        size="lg"
        disabled={!valid}
        onClick={() => {
          onSubmit({
            ...v,
            name: v.name.trim(),
            startWeight: weighted ? v.startWeight : undefined,
            // An interval exercise's "range" is what its timer is, wherever ranges are shown.
            repRange: interval && v.timer ? describeTimer(v.timer).slice(0, 40) : v.repRange,
            timer: interval ? v.timer : undefined,
            perSide: interval ? undefined : v.perSide,
            bar: weighted ? v.bar : undefined,
            lastSet: lastSetFor(v.metric, v.lastSet),
            notes: v.notes?.trim() || undefined,
          });
          if (canShare) contribute(v.name, v.metric, share);
        }}
      >
        {submitLabel}
      </Button>
    </>
  );
}

/**
 * What's per side: the weight (a dumbbell in each hand) and the reps or time (one arm or leg at
 * a time). Until it's changed here, it follows a guess from the name.
 */
function PerSideField({ value, onChange }: { value: ExerciseInput; onChange: (p: PerSide) => void }) {
  const side = perSideOf(value);
  const amount = value.metric === 'time' ? 'time' : 'reps';
  const row = (key: keyof PerSide, label: string, hint: string) => (
    <label className="flex items-center gap-3 py-1">
      <input type="checkbox" className="h-5 w-5" checked={!!side[key]} onChange={(e) => onChange({ ...side, [key]: e.target.checked })} />
      <span className="flex-1">
        <span className="block font-semibold">{label}</span>
        <span className="block text-sm text-dim">{hint}</span>
      </span>
    </label>
  );
  return (
    <div role="group" aria-label="per side" className="flex flex-col gap-1">
      <span className="text-sm font-semibold uppercase tracking-wide text-dim">per side</span>
      {value.metric === 'weight_reps' && row('weight', 'weight is per side', 'a dumbbell in each hand: the weight of one')}
      {row('amount', amount === 'time' ? 'time is per side' : 'reps are per side', 'one arm or leg at a time')}
      {value.perSide === undefined && value.name.trim() && <span className="text-xs text-dim">guessed from the name. change it if it's wrong.</span>}
    </div>
  );
}

/** The bar it's loaded on, for the plates shown while logging. Until it's changed here, a guess from the name. */
function BarField({ value, onChange }: { value: ExerciseInput; onChange: (b: Bar) => void }) {
  return (
    <div className="flex flex-col gap-1">
      <span className="text-sm font-semibold uppercase tracking-wide text-dim">bar</span>
      <Segmented<Bar> label="bar" value={barOf(value)} onChange={onChange} options={BARS.map((b) => ({ value: b, label: b === 'barbell' ? 'barbell' : b === 'none' ? 'none' : BAR_LABELS[b].replace(' bar', '') }))} />
      <span className="text-sm text-dim">
        {value.bar === undefined && value.name.trim() ? 'guessed from the name. ' : ''}for the plates to load. none: dumbbells, machines…
      </span>
    </div>
  );
}

const LAST_SET_HINTS: Record<LastSetType, string> = {
  amrap: 'the last set each week is as many reps as possible (goal reps are the minimum)',
  drop: 'the last set each week is a drop set: lighter, no rest before it',
  failure: 'the last set each week goes to failure',
};

/** The trainer's plan for the last set of every week. */
function LastSetField({ value, metric, onChange }: { value?: LastSetType; metric: Metric; onChange: (t: LastSetType | undefined) => void }) {
  const options = allowedLastSet(metric);
  if (options.length === 0) return null;
  return (
    <Field label="last set">
      <Segmented<'normal' | LastSetType>
        label="last set"
        value={value ?? 'normal'}
        onChange={(t) => onChange(t === 'normal' ? undefined : t)}
        options={[{ value: 'normal', label: 'normal' }, ...options.map((t) => ({ value: t, label: t === 'failure' ? 'failure' : SET_TYPE_NAMES[t] }))]}
      />
      {value && <span className="text-sm text-dim">{LAST_SET_HINTS[value]}</span>}
    </Field>
  );
}
