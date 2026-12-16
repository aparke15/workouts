import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it, vi } from 'vitest';
import { deleteTimer, getAccountSettings, listTimers, saveTimer, updateAccountSettings } from '../../src/db/account';
import { db } from '../../src/db/db';
import { undoable } from '../../src/db/undo';
import { parseBackup, type Backup } from '../../src/domain/backup';
import { describeTimer, newBlock, single, timerSeconds } from '../../src/domain/intervals';
import { phoneSnapshot } from '../../src/sync/backup';

const dir = process.env.TIMER_REPLAY_DIR;
const t = 1_800_000_000_000;

// Exercise real IndexedDB writes and the web undo path. The Swift store
// creates its own records and independently replays the web phone file.
it.skipIf(!dir)('compares standalone account rows, summaries, order and backup round trip', async () => {
  const path = (name: string) => join(dir!, name);
  const read = (name: string) => JSON.parse(readFileSync(path(name), 'utf8'));
  await db.delete();
  await db.open();
  vi.useFakeTimers({ toFake: ['Date'], now: t });
  try {
    expect((await getAccountSettings()).countdown).toBe(5);
    vi.setSystemTime(t + 10);
    await updateAccountSettings({ countdown: 3 });
    vi.setSystemTime(t + 20);
    const bike = await saveTimer(' Bike ', single(newBlock('tabata')));
    vi.setSystemTime(t + 30);
    const minute = await saveTimer('Minute', single(newBlock('emom')));
    vi.setSystemTime(t + 40);
    await saveTimer('Rounds', single(newBlock('amrap')));
    vi.setSystemTime(t + 50);
    const hiit = await saveTimer('HIIT', {
      blocks: [
        { kind: 'work', time: 40 }, { kind: 'rest', time: 20 },
        { kind: 'work', time: 40 }, { kind: 'rest', time: 20 },
      ],
      repeat: 3, restBetween: 60,
    });
    // Hide the edited rest by reducing repeats. It is still part of
    // the prescription, including in a phone backup.
    vi.setSystemTime(t + 55);
    const saved = (await listTimers()).find(row => row.id === hiit)!;
    await saveTimer('HIIT ', { ...saved.timer, repeat: 1, restBetween: 30 }, hiit);
    vi.setSystemTime(t + 60);
    await saveTimer('Spin', single({ kind: 'tabata', work: 20, rest: 10, rounds: 2 }), bike);
    vi.setSystemTime(t + 70);
    const { undo } = await undoable(() => deleteTimer(bike));
    vi.setSystemTime(t + 80);
    await undo();
    vi.setSystemTime(t + 90);
    await deleteTimer(minute);
    vi.setSystemTime(t + 100);
    const web = await phoneSnapshot(db);
    if (process.env.TIMER_STAGE === 'seed') {
      writeFileSync(path('web.json'), JSON.stringify(web));
      return;
    }
    const list = (await listTimers()).map(({ name, timer }) => ({
      name, description: describeTimer(timer), seconds: timerSeconds(timer),
    }));
    expect(read('list.json')).toEqual(list);
    const native = read('native.json');
    expect(parseBackup(native, t + 200).backup).toEqual(native);
    // Keys differ on independent creation. The round trip below compares exact keys.
    const normalized = ({ account }: Backup) => ({
      ...account,
      timers: account.timers!.map(({ id, ...rest }) => rest).sort((a, b) => a.createdAt! - b.createdAt!),
    });
    expect(normalized(native)).toEqual(normalized(web));
    expect(read('web-return.json').account).toEqual(read('web.json').account);
  } finally {
    vi.useRealTimers();
    await db.delete();
  }
});
