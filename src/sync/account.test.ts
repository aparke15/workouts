import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { LiftDB } from '../db/db';
import { accountPendingCount, clearAccountRecords, syncAccount, type AccountRemote, type AccountRemoteRow, type AccountRow } from './account';
import { clearLocalRecords } from './engine';

/** The server's account_records for one account: last write wins, revisions in order. */
function fakeAccountRemote(): AccountRemote & { rows: Map<string, AccountRemoteRow> } {
  const rows = new Map<string, AccountRemoteRow>();
  let rev = 0;
  return {
    rows,
    async push(sent: AccountRow[]) {
      const lost: AccountRemoteRow[] = [];
      for (const r of sent) {
        const key = `${r.kind}/${r.id}`;
        const cur = rows.get(key);
        if (cur && cur.updated_at >= r.updated_at) lost.push(cur);
        else rows.set(key, { ...r, rev: ++rev });
      }
      return lost;
    },
    async pull(after: number, limit: number) {
      return [...rows.values()]
        .filter((r) => r.rev > after)
        .sort((a, b) => a.rev - b.rev)
        .slice(0, limit);
    },
  };
}

let n = 0;
const fresh = () => new LiftDB(`account-test-${++n}`);
const entry = (date: string, weight: number, updatedAt: number) => ({ id: `w-${date}`, date, weight, unit: 'lb' as const, createdAt: 1, updatedAt });

describe('account sync', () => {
  let remote: ReturnType<typeof fakeAccountRemote>;
  beforeEach(() => {
    remote = fakeAccountRemote();
  });

  it("carries weigh-ins and settings between the account's phones, newest write winning", async () => {
    const phone = fresh();
    const tablet = fresh();
    await phone.bodyEntries.add(entry('2026-12-01', 180, 10));
    await phone.accountSettings.add({ id: 'settings', unit: 'kg', createdAt: 1, updatedAt: 10 });
    expect(await accountPendingCount(phone)).toBe(2);
    await syncAccount(phone, remote, 'me');
    expect(await accountPendingCount(phone)).toBe(0);
    expect(await syncAccount(tablet, remote, 'me')).toBe(2);
    expect((await tablet.accountSettings.get('settings'))?.unit).toBe('kg');

    // An older edit loses and takes the stored one; a newer one wins.
    await tablet.bodyEntries.put(entry('2026-12-01', 175, 5));
    await syncAccount(tablet, remote, 'me');
    expect((await tablet.bodyEntries.get('w-2026-12-01'))?.weight).toBe(180);
    await tablet.bodyEntries.put(entry('2026-12-01', 179, 20));
    await syncAccount(tablet, remote, 'me');
    await syncAccount(phone, remote, 'me');
    expect((await phone.bodyEntries.get('w-2026-12-01'))?.weight).toBe(179);
  });

  it('ignores rows it would refuse, keeps them through a space switch, and clears them on sign-out', async () => {
    const phone = fresh();
    remote.rows.set('bodyEntries/bad', { kind: 'bodyEntries', id: 'bad', data: { id: 'bad', updatedAt: 1, date: 'yesterday', unit: 'lb' } as never, updated_at: 1, rev: 99 });
    await syncAccount(phone, remote, 'me');
    expect(await phone.bodyEntries.count()).toBe(0);

    await phone.bodyEntries.add(entry('2026-12-02', 181, 30));
    await clearLocalRecords(phone); // switching spaces
    expect(await phone.bodyEntries.count()).toBe(1);
    await clearAccountRecords(phone); // signing out
    expect(await phone.bodyEntries.count()).toBe(0);
  });
});
