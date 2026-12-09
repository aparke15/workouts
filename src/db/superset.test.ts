import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { db } from './db';
import { copyProgram, loadProgram, reorder, setSupersetWithNext, type FullProgram } from './repo';
import { swap } from './swap';
import { createFromTemplate } from './templates';
import { TEST_TEMPLATE } from './testFixtures';
import { groupSupersets } from '../domain/superset';
import { sortedExercisesFor } from '../ui/screens/Today';

let pid = '';
const exNamed = (f: FullProgram, name: string) => f.exercises.find((e) => e.name === name)!;
const groups = async (programId: string) => {
  const f = (await loadProgram(programId))!;
  const day = f.days.find((d) => d.name === 'strength a')!;
  return groupSupersets(sortedExercisesFor(f, day.id, f.currentWeek)).map((g) => g.map((e) => e.name));
};

beforeEach(async () => {
  await db.delete();
  await db.open();
  pid = await createFromTemplate(TEST_TEMPLATE, 'p');
});

describe('supersets on a day', () => {
  it('are linked and unlinked exercise by exercise', async () => {
    const full = (await loadProgram(pid))!;
    await setSupersetWithNext(exNamed(full, 'overhead press').id, true);
    await setSupersetWithNext(exNamed(full, 'romanian deadlift').id, true);
    expect((await groups(pid)).slice(0, 3)).toEqual([['dumbbell back squat'], ['overhead press', 'romanian deadlift', 'lat pulldown'], ['plank']]);

    await setSupersetWithNext(exNamed(full, 'overhead press').id, false);
    expect((await groups(pid)).slice(0, 3)).toEqual([['dumbbell back squat'], ['overhead press'], ['romanian deadlift', 'lat pulldown']]);
    expect((await db.exercises.get(exNamed(full, 'overhead press').id))!.supersetId).toBeUndefined();
  });

  it('keep the replacement in a swap, are copied with the program, and split when an exercise moves away', async () => {
    const full = (await loadProgram(pid))!;
    await setSupersetWithNext(exNamed(full, 'overhead press').id, true);
    await swap(exNamed(full, 'romanian deadlift').id, 'good morning');
    expect((await groups(pid))[1]).toEqual(['overhead press', 'good morning']);

    const copy = await copyProgram(pid, { name: 'copy', isTemplate: false });
    expect((await groups(copy))[1]).toEqual(['overhead press', 'good morning']);

    const after = (await loadProgram(pid))!;
    const order = sortedExercisesFor(after, exNamed(after, 'overhead press').dayId, after.currentWeek).map((e) => e.id);
    const [press] = order.splice(1, 1);
    order.push(press!);
    await reorder('exercises', order);
    expect((await groups(pid)).every((g) => g.length === 1)).toBe(true);
  });
});
