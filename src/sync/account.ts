import { ACCOUNT_KINDS, getSetting, withoutSyncMark, type AccountKind, type LiftDB, type SyncMark } from '../db/db';
import type { BaseRecord, ID } from '../domain/types';
import { isValidAccountRecord } from '../domain/validate';

/*
 * Sync for the account's own records (body weight, settings): the same last-write-wins as a
 * space (see engine.ts), against the account's rows instead of a space's. It runs whichever
 * space the phone shows, and switching spaces never clears these records.
 */

export interface AccountRow {
  kind: AccountKind;
  id: ID;
  data: BaseRecord;
  updated_at: number;
}

export interface AccountRemoteRow extends AccountRow {
  rev: number;
}

export interface AccountRemote {
  /** Upserts last-write-wins. Returns the stored winner for every row that lost. */
  push(rows: AccountRow[]): Promise<AccountRemoteRow[]>;
  /** This account's rows with rev > `after`, in rev order. */
  pull(after: number, limit: number): Promise<AccountRemoteRow[]>;
}

const BATCH = 400;
type Row = BaseRecord & SyncMark;
const same = (a: object, b: object) => JSON.stringify(a) === JSON.stringify(b);
export const accountCursorKey = (user: ID) => `sync.account:${user}`;

const isRecord = (r: AccountRemoteRow): boolean => (ACCOUNT_KINDS as readonly string[]).includes(r.kind) && r.data?.id === r.id && isValidAccountRecord(r.kind, r.data);

export async function accountPendingCount(d: LiftDB): Promise<number> {
  let n = 0;
  for (const k of ACCOUNT_KINDS) n += await d.recordTable(k).where('dirty').equals(1).count();
  return n;
}

/** Pushes this phone's changes, then pulls everything new. Returns how many rows came down. */
export async function syncAccount(d: LiftDB, remote: AccountRemote, user: ID): Promise<number> {
  for (const kind of ACCOUNT_KINDS) {
    const table = d.recordTable(kind);
    const keys = await table.where('dirty').equals(1).primaryKeys();
    for (let i = 0; i < keys.length; i += BATCH) {
      const rows = (await table.bulkGet(keys.slice(i, i + BATCH))).filter((r): r is Row => r !== undefined && r.dirty === 1);
      if (!rows.length) continue;
      const lost = await remote.push(rows.map((r) => ({ kind, id: r.id, data: withoutSyncMark(r), updated_at: r.updatedAt })));
      const winners = new Map(lost.filter((l) => l.kind === kind && isRecord(l)).map((l) => [l.id, l]));
      await d.syncWrite(async () => {
        for (const sent of rows) {
          const cur = await table.get(sent.id);
          if (!cur || !same(cur, sent)) continue; // edited again meanwhile: goes up next time
          const w = winners.get(sent.id);
          if (w) await table.put(withoutSyncMark(w.data as Row));
          else await table.update(sent.id, { dirty: undefined });
        }
      });
    }
  }

  let pulled = 0;
  let cursor = Number((await getSetting(accountCursorKey(user), d)) ?? 0);
  for (;;) {
    const rows = await remote.pull(cursor, 1000);
    if (!rows.length) return pulled;
    await d.syncWrite(async () => {
      for (const row of rows) {
        cursor = Math.max(cursor, row.rev);
        if (!isRecord(row)) continue;
        const table = d.recordTable(row.kind);
        const local = await table.get(row.id);
        if (local?.dirty === 1 && local.updatedAt >= row.updated_at) continue;
        if (local && local.dirty !== 1 && same(withoutSyncMark(local), row.data)) continue;
        await table.put(withoutSyncMark(row.data as Row));
        pulled++;
      }
      await d.settings.put({ key: accountCursorKey(user), value: String(cursor) });
    });
  }
}

/** Empties this phone's personal records (on sign-out or account deletion). */
export async function clearAccountRecords(d: LiftDB): Promise<void> {
  await d.syncWrite(async () => {
    for (const k of ACCOUNT_KINDS) await d.recordTable(k).clear();
    await d.settings.where('key').startsWith('sync.account:').delete();
  });
}
