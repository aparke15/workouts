import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { checkInFor, setCheckIn } from './checkIns';
import { db } from './db';
import { undoable } from './undo';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('saving check-ins', () => {
  it("writes one per week, trimmed, and changing it updates the same record", async () => {
    await setCheckIn('2026-12-06', { sleep: 4, text: '  slept badly tuesday  ' });
    expect(await checkInFor('2026-12-06')).toMatchObject({ id: 'checkin-2026-12-06', weekStart: '2026-12-06', sleep: 4, text: 'slept badly tuesday', dirty: 1 });
    const first = (await checkInFor('2026-12-06'))!;
    await setCheckIn('2026-12-06', { sleep: 4, energy: 2 });
    const second = (await checkInFor('2026-12-06'))!;
    expect(second).toMatchObject({ energy: 2, createdAt: first.createdAt });
    expect(second.text).toBeUndefined();
    expect(await db.checkIns.count()).toBe(1);
  });

  it('deletes it when emptied, and undo brings it back', async () => {
    await setCheckIn('2026-12-06', { soreness: 5 });
    const { undo } = await undoable(() => setCheckIn('2026-12-06', { text: ' ' }));
    expect(await checkInFor('2026-12-06')).toBeUndefined();
    expect((await db.checkIns.get('checkin-2026-12-06'))?.deletedAt).toBeDefined(); // a deletion marker, to sync
    await undo();
    expect(await checkInFor('2026-12-06')).toMatchObject({ soreness: 5 });
    // Emptying one that doesn't exist writes nothing.
    await setCheckIn('2026-11-29', {});
    expect(await db.checkIns.get('checkin-2026-11-29')).toBeUndefined();
  });
});
