import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { bodyEntryOn, deleteBodyEntry, listBodyEntries, logBody } from '../../src/db/account';
import { bodyTrend, trendChange } from '../../src/domain/body';

it('records account writes and local calendar trends for native Progress', async () => {
  const zone = 'America/New_York';
  vi.stubEnv('TZ', zone);
  const path = 'ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/body-progress.json';
  try {
    await db.bodyEntries.clear();
    const writes: Parameters<typeof logBody>[0][] = [
      { date: '2026-03-09', weight: 157.4, unit: 'lb' },
      { date: '2026-03-02', weight: 100, unit: 'kg' },
      { date: '2026-03-03', weight: 71.25, unit: 'kg' },
      { date: '2026-03-08', weight: 60, bodyFat: 14, unit: 'kg' },
      { date: '2026-03-08', bodyFat: 15.25, unit: 'lb' },
      { date: '2026-10-02', weight: 162.2, unit: 'lb' },
      { date: '2026-10-03', weight: 100, unit: 'kg' },
      { date: '2026-10-26', weight: 158, unit: 'lb' },
      { date: '2026-10-27', weight: 72.1, unit: 'kg' },
      { date: '2026-11-01', weight: 200, unit: 'kg' },
      { date: '2026-11-02', weight: 153.9, unit: 'lb' },
      { date: '2026-11-03', bodyFat: 17.5, unit: 'lb' },
    ];
    for (const write of writes) await logBody(write);
    const removed = (await bodyEntryOn('2026-11-01'))!;
    await deleteBodyEntry(removed.id);
    expect(await bodyEntryOn(removed.date)).toBeUndefined();
    const rows = await listBodyEntries();
    const cases = (['kg', 'lb'] as const).map(unit => {
      const points = bodyTrend(rows, unit);
      return { unit, points, change: trendChange(points, 30) };
    });
    expect(cases[0]?.points[0]?.at).toBe(Date.parse('2026-03-02T05:00:00Z'));
    const content = JSON.stringify({ zone, writes, deleted: removed.id, cases }) + '\n';
    if (process.env.WRITE_BODY_CASES === '1') writeFileSync(path, content);
    expect(readFileSync(path, 'utf8')).toEqual(content);
  } finally {
    await db.bodyEntries.clear();
    vi.unstubAllEnvs();
  }
});
