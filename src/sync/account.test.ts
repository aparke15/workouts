import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { LiftDB } from '../db/db';
import { accountPendingCount, clearAccountRecords, syncAccount, type AccountRemote } from './account';
import { clearLocalRecords } from './engine';
import { TestServer } from './testRemote';

let n = 0;
const fresh = () => new LiftDB(`account-test-${++n}`);
const entry = (date: string, weight: number, updatedAt: number) => ({ id: `w-${date}`, date, weight, unit: 'lb' as const, createdAt: 1, updatedAt });

describe('account sync', () => {
  let server: TestServer;
  let me: string;
  let remote: AccountRemote;
  beforeAll(async () => {
    server = await TestServer.start();
  });
  beforeEach(async () => {
    me = await server.newUser('individual');
    remote = server.accountRemote(me);
  });

  it("carries weigh-ins and settings between the account's phones, newest write winning", async () => {
    const phone = fresh();
    const tablet = fresh();
    await phone.bodyEntries.add(entry('2026-12-01', 180, 10));
    await phone.accountSettings.add({ id: 'settings', unit: 'kg', createdAt: 1, updatedAt: 10 });
    expect(await accountPendingCount(phone)).toBe(2);
    await syncAccount(phone, remote, me);
    expect(await accountPendingCount(phone)).toBe(0);
    expect(await syncAccount(tablet, remote, me)).toBe(2);
    expect((await tablet.accountSettings.get('settings'))?.unit).toBe('kg');

    // An older edit loses and takes the stored one; a newer one wins.
    await tablet.bodyEntries.put(entry('2026-12-01', 175, 5));
    await syncAccount(tablet, remote, me);
    expect((await tablet.bodyEntries.get('w-2026-12-01'))?.weight).toBe(180);
    await tablet.bodyEntries.put(entry('2026-12-01', 179, 20));
    await syncAccount(tablet, remote, me);
    await syncAccount(phone, remote, me);
    expect((await phone.bodyEntries.get('w-2026-12-01'))?.weight).toBe(179);
  });

  it('ignores rows it would refuse, keeps them through a space switch, and clears them on sign-out', async () => {
    const phone = fresh();
    await server.ownerWriteAccount(me, { kind: 'bodyEntries', id: 'bad', data: { id: 'bad', updatedAt: 1, date: 'yesterday', unit: 'lb' }, updated_at: 1 });
    await syncAccount(phone, remote, me);
    expect(await phone.bodyEntries.count()).toBe(0);

    await phone.bodyEntries.add(entry('2026-12-02', 181, 30));
    await clearLocalRecords(phone); // switching spaces
    expect(await phone.bodyEntries.count()).toBe(1);
    await clearAccountRecords(phone); // signing out
    expect(await phone.bodyEntries.count()).toBe(0);
  });
});
