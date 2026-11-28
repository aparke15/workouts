import { db, getSetting, setSetting } from './db';
import { addDay, addExercise, copyProgram, createProgram, setActiveProgram, tx, updateDay, type ExerciseInput } from './repo';
import type { Progression } from '../domain/types';

const dp: Progression = { type: 'double_progression', increment: 5, unit: 'lb' };
const none: Progression = { type: 'none', increment: 0, unit: 'lb' };

const lift = (name: string, repRange: string, startWeight?: number): ExerciseInput => ({
  name,
  metric: 'weight_reps',
  repRange,
  defaultSets: 3,
  startWeight,
  progression: dp,
  restSeconds: 90,
});

const STRENGTH_A: ExerciseInput[] = [
  lift('dumbbell back squat', '8-12', 65),
  lift('overhead press', '8-12', 145),
  lift('romanian deadlift', '8-12'),
  lift('lat pulldown', '10-15'),
  { name: 'plank', metric: 'time', repRange: '30s-45s', defaultSets: 4, progression: none, restSeconds: 60 },
  { name: 'glute hyperextension', metric: 'reps_only', repRange: '12-20', defaultSets: 3, progression: none, restSeconds: 60 },
];

const CARDIO: ExerciseInput = { name: 'cardio (edit me)', metric: 'time', repRange: '20m-30m', defaultSets: 1, progression: none, restSeconds: 0 };

/** Builds the starting template, then an active program from it. Runs once per device. */
export async function seedIfNeeded(): Promise<void> {
  if ((await getSetting('seeded')) === '1') return;
  await tx(async () => {
    if ((await getSetting('seeded')) === '1') return;
    if ((await db.programs.count()) === 0) {
      const tpl = await createProgram({ name: 'current program (template)', weeks: 6, isTemplate: true, notes: '' });
      const days = [
        ['strength a', 'strength'],
        ['cardio a', 'cardio'],
        ['strength b', 'strength'],
        ['cardio b', 'cardio'],
        ['strength c', 'strength'],
      ] as const;
      for (const [name, type] of days) {
        const dayId = await addDay(tpl, name, type);
        if (name === 'strength a') for (const ex of STRENGTH_A) await addExercise(dayId, ex);
        else if (type === 'cardio') await addExercise(dayId, CARDIO);
        else await updateDay(dayId, { notes: 'placeholder: add exercises in the program editor' });
      }
      const active = await copyProgram(tpl, { name: 'current program', isTemplate: false });
      await setActiveProgram(active);
    }
    await setSetting('seeded', '1');
  });
}
