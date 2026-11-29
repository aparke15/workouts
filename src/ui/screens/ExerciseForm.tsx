import { useState } from 'react';
import { parseRepRange } from '../../domain/repRange';
import type { Metric, ProgressionType, Unit } from '../../domain/types';
import type { ExerciseInput } from '../../db/repo';
import { LIMITS } from '../../domain/validate';
import { Button, Field, NumberInput, Segmented, inputCls } from '../components/ui';

export const blankExercise = (): ExerciseInput => ({
  name: '',
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  startWeight: undefined,
  progression: { type: 'double_progression', increment: 5, unit: 'lb' },
  restSeconds: 90,
});

export function ExerciseForm({ initial, submitLabel, onSubmit }: { initial: ExerciseInput; submitLabel: string; onSubmit: (v: ExerciseInput) => void }) {
  const [v, setV] = useState<ExerciseInput>(initial);
  const range = parseRepRange(v.repRange);
  const rangeOk = range !== null && (v.metric === 'time' ? range.kind === 'seconds' : range.kind === 'reps');
  const valid = v.name.trim() !== '' && v.name.length <= LIMITS.name && rangeOk && v.defaultSets >= 0;
  const weighted = v.metric === 'weight_reps';

  return (
    <>
      <Field label="name">
        <input className={inputCls} value={v.name} autoFocus={!initial.name} onChange={(e) => setV({ ...v, name: e.target.value })} placeholder="e.g. hip thrust" />
      </Field>
      <Field label="metric">
        <Segmented<Metric>
          label="metric"
          value={v.metric}
          onChange={(metric) => setV({ ...v, metric, repRange: metric === 'time' && v.metric !== 'time' ? '30s-45s' : metric !== 'time' && v.metric === 'time' ? '8-12' : v.repRange })}
          options={[
            { value: 'weight_reps', label: 'weight × reps' },
            { value: 'reps_only', label: 'reps' },
            { value: 'time', label: 'time' },
          ]}
        />
      </Field>
      <div className="grid grid-cols-2 gap-3">
        <Field label="sets">
          <NumberInput label="sets" className="h-12 text-lg" value={v.defaultSets} onChange={(n) => setV({ ...v, defaultSets: Math.min(LIMITS.sets, Math.max(0, Math.round(n ?? 0))) })} />
        </Field>
        <Field label={v.metric === 'time' ? 'time range' : 'rep range'}>
          <input
            className={`${inputCls} ${rangeOk ? '' : 'border-red-500'}`}
            value={v.repRange}
            onChange={(e) => setV({ ...v, repRange: e.target.value })}
            placeholder={v.metric === 'time' ? '30s-45s' : '8-12'}
          />
        </Field>
      </div>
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
      <Field label="rest (seconds)">
        <NumberInput label="rest seconds" className="h-12 text-lg" value={v.restSeconds} onChange={(n) => setV({ ...v, restSeconds: Math.min(3600, Math.max(0, Math.round(n ?? 0))) })} />
      </Field>
      <Button variant="primary" size="lg" disabled={!valid} onClick={() => onSubmit({ ...v, name: v.name.trim(), startWeight: weighted ? v.startWeight : undefined })}>
        {submitLabel}
      </Button>
    </>
  );
}
