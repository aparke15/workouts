import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { deleteProgram, listPrograms, listRecentlyDeleted, loadProgram, programHasTraining, restoreProgram } from '../../src/db/repo';
import { loadStatsInput } from '../../src/db/stats';
import { undoable } from '../../src/db/undo';
import { parseBackup } from '../../src/domain/backup';
import { trainingByDay } from '../../src/domain/calendar';
import { RECORD_KINDS } from '../../src/domain/kinds';
import { buildHistories } from '../../src/domain/stats';
import { phoneSnapshot } from '../../src/sync/backup';

const dir = process.env.RECOVERY_REPLAY_DIR;
const read = (name: string) => JSON.parse(readFileSync(join(dir!, name + '.json'), 'utf8'));

// Load only the common starting rows. Observe each web transition with
// repository, calendar and stats reads before opening the Swift transcript.
async function observe() {
  const [workouts, days, programs, exercises, logs] = await Promise.all([
    db.workouts.toArray(), db.days.toArray(), db.programs.toArray(), db.exercises.toArray(), db.setLogs.toArray(),
  ]);
  const full = await loadProgram('p');
  const snapshot = await phoneSnapshot(db);
  return {
    program: snapshot.spaces[0]!.records.programs!.find(p => p.id === 'p'),
    recent: (await listRecentlyDeleted()).map(p => p.id),
    lineup: (await listPrograms()).map(e => [e.program.id, e.status]).sort(),
    calendar: [...trainingByDay({ workouts, days, programs, exercises, logs }).values()].flat().length,
    histories: buildHistories(await loadStatsInput()).size,
    week: full?.currentWeek ?? null,
    // Keep the visible log IDs from loadProgram, comparing their portable
    // payloads without the IndexedDB-only dirty bit.
    logs: full?.logs.map(log => snapshot.spaces[0]!.records.setLogs!.find(row => row.id === log.id)) ?? [],
  };
}

it.skipIf(!dir)('compares delete, undo, delete again and later recovery including the queue', async () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  try {
    vi.setSystemTime(600);
    const file = read('input');
    const parsed = parseBackup(file, Date.now());
    expect(parsed.backup).toEqual(file);
    for (const kind of RECORD_KINDS) await db.recordTable(kind).bulkPut(parsed.backup!.spaces[0]!.records[kind] ?? []);
    expect(await programHasTraining('p')).toBe(true);
    expect(await programHasTraining('q')).toBe(false);
    const web = [await observe()];
    vi.setSystemTime(1000);
    const { undo } = await undoable(() => deleteProgram('p'));
    web.push(await observe());
    vi.setSystemTime(2000);
    await undo();
    web.push(await observe());
    vi.setSystemTime(3000);
    await deleteProgram('p');
    web.push(await observe());
    const boundary = 3000 + 30 * 86_400_000;
    expect((await listRecentlyDeleted(boundary - 1)).map(p => p.id)).toEqual(['p']);
    expect(await listRecentlyDeleted(boundary)).toEqual([]);
    vi.setSystemTime(86_403_000);
    await restoreProgram('p');
    web.push(await observe());
    const after = (await phoneSnapshot(db)).spaces[0]!.records;
    for (const kind of ['setLogs', 'workouts', 'programStates', 'days', 'exercises', 'setPlans'] as const) {
      expect(after[kind]).toEqual(file.spaces[0].records[kind]);
    }
    expect(JSON.parse(JSON.stringify(web))).toEqual(read('results'));
  } finally {
    vi.useRealTimers();
  }
});
