import { useState } from 'react';
import { startWorkoutTemplate } from '../../db/oneOff';
import { WORKOUT_TEMPLATES, type WorkoutTemplate } from '../../db/workoutTemplates';
import { EQUIPMENT_FILTERS, SHORT_MINUTES, byType, matchesWorkout, minutesText, type WorkoutFilters } from '../../domain/templateInfo';
import { FilterChips, TemplateCard, TemplateContents, TemplateSection } from '../components/templates';
import { BottomSheet, Button, Empty, Header } from '../components/ui';
import { run, useAccountSettings } from '../hooks';
import { unlockAudio } from '../restTimer';
import { go } from '../router';

/** Workout templates: pick one, look it over, start it as a one-off. Anyone can, a trainer's client too. */
export function WorkoutTemplatesScreen() {
  const unit = useAccountSettings()?.unit;
  const [filters, setFilters] = useState<WorkoutFilters>({});
  const [shown, setShown] = useState<WorkoutTemplate>();
  if (!unit) return null;
  const groups = byType(WORKOUT_TEMPLATES.filter((t) => matchesWorkout(t, filters)));
  const start = (t: WorkoutTemplate) => {
    unlockAudio();
    run(startWorkoutTemplate(t, unit).then(() => go({ name: 'today' }, true)));
  };
  return (
    <>
      <Header title="workout templates" sub="one-offs, outside any program" back={{ name: 'today' }} />
      <main className="flex flex-col gap-4 p-4">
        <FilterChips
          label="filter workouts"
          chips={[
            { label: `${SHORT_MINUTES} min or less`, on: filters.short === true, toggle: () => setFilters((f) => ({ ...f, short: !f.short })) },
            ...EQUIPMENT_FILTERS.map((q) => ({ label: q, on: filters.equipment === q, toggle: () => setFilters((f) => ({ ...f, equipment: f.equipment === q ? undefined : q })) })),
          ]}
        />
        {groups.length === 0 && (
          <Empty>
            no workouts match.{' '}
            <button type="button" className="h-11 font-semibold text-ink underline" onClick={() => setFilters({})}>
              clear filters
            </button>
          </Empty>
        )}
        {groups.map(([type, list]) => (
          <TemplateSection key={type} title={type}>
            <ul className="flex flex-col gap-2">
              {list.map((t) => (
                <TemplateCard key={t.id} title={t.name} meta={`${minutesText([t.exercises])} · ${t.level}`} summary={t.summary} onPick={() => setShown(t)} />
              ))}
            </ul>
          </TemplateSection>
        ))}
      </main>
      {shown && (
        <BottomSheet open onClose={() => setShown(undefined)} title={shown.name}>
          <TemplateContents summary={shown.summary} about={shown.about} equipment={shown.equipment} days={[{ exercises: shown.exercises }]} unit={unit} />
          <Button variant="primary" size="lg" onClick={() => start(shown)}>
            ▶ start workout
          </Button>
        </BottomSheet>
      )}
    </>
  );
}
