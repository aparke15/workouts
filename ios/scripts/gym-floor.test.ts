import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { getAccountSettings, updateAccountSettings } from '../../src/db/account';
import { addDay, addExercise, createProgram, updateExercise, type ExerciseInput } from '../../src/db/repo';
import { phoneSnapshot } from '../../src/sync/backup';
import { parseBackup } from '../../src/domain/backup';
import { barOf, usesBar, loadFor, plateSetFor, warmupRamp, COMMON_BARS, PLATE_CHOICES } from '../../src/domain/plates';
import type { Exercise, Unit } from '../../src/domain/types';

const dir = process.env.GYM_REPLAY_DIR;
const t = 1_800_000_000_000;

it.skipIf(!dir)('compares equipment, per-side loads, ramps, account and exercise Files round trips', async () => {
  const path = (name: string) => join(dir!, name);
  const read = (name: string) => JSON.parse(readFileSync(path(name), 'utf8'));
  await db.delete();
  await db.open();
  vi.useFakeTimers({ now: t, toFake: ['Date'] });
  try {
    const defaults = (await getAccountSettings()).plates;
    await updateAccountSettings({ unit: 'kg', countdown: 3 });
    vi.setSystemTime(t + 10);
    await updateAccountSettings({ plates: { lb: { bar: 35, plates: [45, 25, 10, 5, 2.5] } } });
    vi.setSystemTime(t + 20);
    await updateAccountSettings({ plates: { kg: { bar: 17.5, plates: [25, 20, 15, 10, 5, 2.5, 1.25] } } });
    const saved = (await getAccountSettings()).plates;
    const program = await createProgram({ name: 'Gym', weeks: 2, isTemplate: false });
    const day = await addDay(program, 'Mixed', 'strength');
    const exercise: ExerciseInput = {
      name: 'Overhead press', metric: 'weight_reps', repRange: '8-12', defaultSets: 2, restSeconds: 90,
      progression: { type: 'double_progression', increment: 5, unit: 'lb' }, notes: 'Cue',
    };
    const id = await addExercise(day, exercise);
    await updateExercise(id, { ...exercise, startWeight: 60, bar: 'ez', progression: { ...exercise.progression, unit: 'kg' } });
    const web = await phoneSnapshot(db);
    if (process.env.GYM_STAGE === 'seed') {
      writeFileSync(path('web.json'), JSON.stringify(web));
      return;
    }
    const cases: Parameters<typeof barOf>[0][] = [
      ...['Overhead press', 'Dumbbell back squat', 'EZ-bar curl', 'Hex bar deadlift', 'Air squat', 'OHP',
        '矢squat', 'Custom'].map(name => ({ name, metric: 'weight_reps' as const })),
      { name: 'Custom', metric: 'weight_reps', bar: 'ez' },
      { name: 'Squat', metric: 'weight_reps', bar: 'none' },
      { name: 'Squat', metric: 'weight_reps', perSide: { weight: true } },
      { name: 'Squat', metric: 'reps_only', bar: 'barbell' },
      { name: 'Squat', metric: 'time', bar: 'trap' },
      { name: 'Squat', metric: 'interval', bar: 'ez' },
    ];
    const loads = [];
    for (const settings of [defaults, saved]) {
      for (const unit of ['lb', 'kg'] as Unit[]) {
        for (const bar of ['barbell', 'ez', 'trap'] as const) {
          const set = plateSetFor(bar, unit, settings);
          for (const weight of [0, 40, 45, 60, 62.5, 65, 135, 137.5, 140, 225, 2001]) {
            loads.push({ set, weight, result: loadFor(weight, set), ramp: warmupRamp(weight, set) });
          }
        }
      }
    }
    expect(read('swift.json')).toEqual({
      guesses: cases.map(ex => ({ bar: barOf(ex), show: usesBar(ex) })),
      bars: COMMON_BARS, choices: PLATE_CHOICES, loads,
    });
    const native = read('native.json');
    expect(parseBackup(native, t + 200).backup).toEqual(native);
    expect(native.account).toEqual(web.account);
    expect(read('web-return.json').account).toEqual(web.account);
    const pick = (row: Partial<ExerciseInput>) => ({
      name: row.name, bar: row.bar, startWeight: row.startWeight, progression: row.progression,
    });
    const first = web.spaces[0]!.records.exercises![0]!;
    expect(pick(native.spaces[0].records.exercises[0])).toEqual(pick(first as Exercise));
    expect(read('web-return.json').spaces[0].records.exercises).toEqual(read('web.json').spaces[0].records.exercises);
  } finally {
    vi.useRealTimers();
    await db.delete();
  }
});
