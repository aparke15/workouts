import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { ACCOUNT_KINDS, LiftDB, type AccountKind } from '../db/db';
import { accountPendingCount, accountRecordSet, syncAccount } from './account';
import type { Remote } from './replicator';
import { clearAccount, clearSpace } from './spaceLifecycle';
import { refusedRecords, replicate } from './replicator';
import { SteeredRemote, TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

let n = 0;
const fresh = () => new LiftDB(`account-test-${++n}`);
const entry = (date: string, weight: number, updatedAt: number) => ({ id: `w-${date}`, date, weight, unit: 'lb' as const, createdAt: 1, updatedAt });

describe('account sync', () => {
  let server: TestServer;
  let me: string;
  let remote: Remote<AccountKind>;
  beforeAll(async () => {
    server = await TestServer.start();
  }, START_TIMEOUT_MS);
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

  it("carries weekly check-ins between the account's phones, deletions too", async () => {
    const phone = fresh();
    const tablet = fresh();
    await phone.checkIns.add({ id: 'checkin-2026-12-06', weekStart: '2026-12-06', sleep: 4, text: 'ok', createdAt: 1, updatedAt: 10 });
    await syncAccount(phone, remote, me);
    await syncAccount(tablet, remote, me);
    expect(await tablet.checkIns.get('checkin-2026-12-06')).toMatchObject({ sleep: 4, text: 'ok' });
    await tablet.checkIns.update('checkin-2026-12-06', { deletedAt: 20, updatedAt: 20 });
    await syncAccount(tablet, remote, me);
    await syncAccount(phone, remote, me);
    expect((await phone.checkIns.get('checkin-2026-12-06'))?.deletedAt).toBe(20);
  });

  it("compares a saved timer's nested objects whatever their key order, but keeps array order and null", async () => {
    const work = { time: 45, kind: 'work' as const };
    const rest = { time: 15, kind: 'rest' as const };
    const saved = { id: 't1', name: 'intervals', timer: { blocks: [work, rest], repeat: 1, restBetween: 0 }, createdAt: 1, updatedAt: 10 };
    const phone = fresh();
    await phone.timers.add({ ...saved }); // the dirty mark is set on the object added
    const watched = new SteeredRemote(remote);
    expect(await syncAccount(phone, watched, me)).toBe(0);
    // The echo did come, with the block's keys the other way round.
    expect(watched.pulled.map((row) => JSON.stringify((row.data as typeof saved).timer.blocks[0]))).toEqual(['{"kind":"work","time":45}']);

    // A clean copy that differs only in the order of its blocks takes the server's.
    const tablet = fresh();
    await tablet.syncWrite(() => tablet.timers.put({ ...saved, timer: { ...saved.timer, blocks: [rest, work] } }));
    expect(await syncAccount(tablet, remote, me)).toBe(1);
    expect((await tablet.timers.get('t1'))?.timer.blocks).toEqual([work, rest]);

    // So does one with a null where the server's has no property.
    const other = fresh();
    await other.syncWrite(() => other.timers.put({ ...saved, deletedAt: null } as never));
    expect(await syncAccount(other, remote, me)).toBe(1);
    expect(await other.timers.get('t1')).not.toHaveProperty('deletedAt');
  });

  it("a phone already in use keeps its cursor (the old settings key) and doesn't pull everything again", async () => {
    const phone = fresh();
    await phone.bodyEntries.add(entry('2026-12-03', 182, 40));
    await syncAccount(phone, remote, me);
    const tablet = fresh();
    for (const e of await phone.bodyEntries.toArray()) await tablet.syncWrite(() => tablet.bodyEntries.put(e));
    await tablet.settings.put({ key: `sync.account:${me}`, value: (await phone.settings.get(`sync.account:${me}`))!.value });
    const watched = new SteeredRemote(remote);
    await syncAccount(tablet, watched, me);
    expect(watched.pulled).toEqual([]);
  });

  it('a refused weigh-in stays on the phone while the rest syncs, and goes on sign-out', async () => {
    const phone = fresh();
    const tablet = fresh();
    await phone.bodyEntries.add({ ...entry('2026-12-04', 180, 10), note: 'x'.repeat(10_001) } as never);
    await phone.accountSettings.add({ id: 'settings', unit: 'kg', createdAt: 1, updatedAt: 10 });
    await syncAccount(phone, remote, me);
    expect(await accountPendingCount(phone)).toBe(0);
    expect((await refusedRecords(phone)).map((x) => [x.id, x.reason])).toEqual([['w-2026-12-04', 'too large']]);
    await syncAccount(tablet, remote, me);
    expect((await tablet.accountSettings.get('settings'))?.unit).toBe('kg');
    expect(await tablet.bodyEntries.count()).toBe(0);
    // Switching spaces keeps it listed; signing out clears it.
    await clearSpace(phone);
    expect(await refusedRecords(phone)).toHaveLength(1);
    await clearAccount(phone);
    expect(await refusedRecords(phone)).toEqual([]);
    expect(await phone.settings.where('key').startsWith('sync.refused').count()).toBe(0);
  });

  it('a refused check-in is not overwritten by a server copy the same age', async () => {
    const phone = fresh();
    const tablet = fresh();
    const id = 'checkin-2026-12-06';
    await phone.checkIns.add({ id, weekStart: '2026-12-06', text: 'ok', createdAt: 1, updatedAt: 10 });
    await syncAccount(phone, remote, me);
    await syncAccount(tablet, remote, me);
    await tablet.checkIns.update(id, { text: 'theirs', updatedAt: 20 });
    await syncAccount(tablet, remote, me);
    const mine = 'x'.repeat(10_001);
    await phone.checkIns.update(id, { text: mine, updatedAt: 20 });
    expect(await syncAccount(phone, remote, me)).toBe(0);
    expect((await phone.checkIns.get(id))?.text).toBe(mine);
    expect((await refusedRecords(phone)).map((x) => [x.id, x.reason])).toEqual([[id, 'too large']]);
    expect(await accountPendingCount(phone)).toBe(0);
  });

  it('ignores rows it would refuse, keeps them through a space switch, and clears them on sign-out', async () => {
    const phone = fresh();
    await server.ownerWriteAccount(me, { kind: 'bodyEntries', id: 'bad', data: { id: 'bad', updatedAt: 1, date: 'yesterday', unit: 'lb' }, updated_at: 1 });
    await syncAccount(phone, remote, me);
    expect(await phone.bodyEntries.count()).toBe(0);

    await phone.bodyEntries.add(entry('2026-12-02', 181, 30));
    await clearSpace(phone); // switching spaces
    expect(await phone.bodyEntries.count()).toBe(1);
    await clearAccount(phone); // signing out
    expect(await phone.bodyEntries.count()).toBe(0);
  });

  it('a kind added in an update comes down, though the old app had pulled past it', async () => {
    const phone = fresh();
    await phone.bodyEntries.add(entry('2026-12-05', 180, 10));
    await phone.accountSettings.add({ id: 'settings', unit: 'kg', createdAt: 1, updatedAt: 10 });
    await syncAccount(phone, remote, me);
    await phone.bodyEntries.add(entry('2026-12-06', 181, 10)); // after the settings, so the old app's cursor passes them
    await syncAccount(phone, remote, me);

    // The app before account settings synced.
    const tablet = fresh();
    await replicate(tablet, { ...accountRecordSet(me), kinds: ACCOUNT_KINDS.filter((k) => k !== 'accountSettings') }, remote);
    expect(await tablet.bodyEntries.count()).toBe(2);
    expect(await tablet.accountSettings.count()).toBe(0);
    // Updated: only the settings are new here.
    expect(await syncAccount(tablet, remote, me)).toBe(1);
    expect((await tablet.accountSettings.get('settings'))?.unit).toBe('kg');
    expect(await syncAccount(tablet, remote, me)).toBe(0);
  });

  it('a phone from before kinds were stored with the cursor pulls the account again once', async () => {
    const phone = fresh();
    await phone.accountSettings.add({ id: 'settings', unit: 'kg', createdAt: 1, updatedAt: 10 });
    await syncAccount(phone, remote, me);
    const tablet = fresh();
    await replicate(tablet, { ...accountRecordSet(me), kinds: ['bodyEntries', 'timers'] }, remote);
    const { rev } = JSON.parse((await tablet.settings.get(`sync.account:${me}`))!.value) as { rev: number };
    await tablet.settings.put({ key: `sync.account:${me}`, value: String(rev) });
    expect(await syncAccount(tablet, remote, me)).toBe(1);
    expect((await tablet.accountSettings.get('settings'))?.unit).toBe('kg');
    const watched = new SteeredRemote(remote);
    await syncAccount(tablet, watched, me);
    expect(watched.pulled).toEqual([]);
    // On the phone that made them, nothing is stored again.
    const { rev: phoneRev } = JSON.parse((await phone.settings.get(`sync.account:${me}`))!.value) as { rev: number };
    await phone.settings.put({ key: `sync.account:${me}`, value: String(phoneRev) });
    expect(await syncAccount(phone, remote, me)).toBe(0);
  });
});
