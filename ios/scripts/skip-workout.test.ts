import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { finishDay, loadProgram, logSet, unskipDay } from '../../src/db/repo';
import { undoable } from '../../src/db/undo';
import { currentSession, discardWorkout, startWorkout } from '../../src/db/workout';
import { parseBackup } from '../../src/domain/backup';
import { RECORD_KINDS } from '../../src/domain/kinds';
import { canUnskip, dayHasDoneSets, isDayComplete, isDaySkipped, nextDay } from '../../src/domain/progress';

const dir = process.env.SKIP_REPLAY_DIR;
const read = (name: string) => JSON.parse(readFileSync(join(dir!, name + '.json'), 'utf8'));

async function observe() {
  const full = (await loadProgram('p'))!;
  return {
    week: full.currentWeek,
    next: nextDay(full, full.currentWeek)?.id ?? null,
    days: full.days.map(({ id }) => {
      if (isDaySkipped(full, id, 1)) return canUnskip(full, 1) ? 'skipped' : 'locked';
      if (isDayComplete(full, id, 1)) return 'done';
      return dayHasDoneSets(full, id, 1) ? 'partial' : 'open';
    }),
    running: !!(await currentSession()),
    workouts: await db.workouts.count(),
    logs: full.logs.map(l => [l.setPlanId, l.done, l.actualWeight ?? null, l.actualReps ?? null, l.date]).sort(),
    goals: full.plans.map(p => [p.id, p.goalWeight ?? null, p.goalReps ?? null]).sort(),
  };
}

// Only the common starting backup crosses into IndexedDB. Replay the actions
// independently before reading SQLite's observations, ignoring random log IDs.
it.skipIf(!dir)('matches workout skips, undo, week advancement, reopening, training and a peer set', async () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  try {
    vi.setSystemTime(150);
    const file = read('input');
    const parsed = parseBackup(file, Date.now());
    expect(parsed.backup).toEqual(file);
    for (const kind of RECORD_KINDS) await db.recordTable(kind).bulkPut(parsed.backup!.spaces[0]!.records[kind] ?? []);
    const results = [await observe()];
    async function step<T>(time: number, action: () => Promise<T>) {
      vi.setSystemTime(time);
      const output = await action();
      results.push(await observe());
      return output;
    }
    const skip = () => finishDay('p', 'a', 1);
    const unskip = () => unskipDay('p', 'a', 1);
    const first = await step(200, () => undoable(skip));
    await step(300, first.undo);
    await step(400, skip);
    await step(500, () => finishDay('p', 'b', 1));
    const reopened = await step(600, () => undoable(unskip));
    await step(700, reopened.undo);
    await step(800, async () => {
      await unskip();
      await startWorkout('p', 'a', 1);
    });
    await step(900, () => discardWorkout());
    await step(1000, () => logSet('ax:w1:s1', { weight: 65, reps: 12 }));
    const partial = await step(1100, () => undoable(skip));
    await step(1200, partial.undo);
    await step(1300, skip);
    expect(results).toEqual(read('results'));
  } finally {
    vi.useRealTimers();
  }
});
