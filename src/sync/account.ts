import { ACCOUNT_KINDS, type AccountKind, type LiftDB } from '../db/db';
import type { ID } from '../domain/types';
import { isValidAccountRecord } from '../domain/validate';
import { REFUSED_PREFIX, pendingIn, replicate, type RecordSet, type Remote } from './replicator';

/*
 * Account records (body weight, settings, saved timers): synced by the same replicator as a
 * space (replicator.ts), against the account's rows instead of a space's. They sync whichever
 * space the phone shows, and switching spaces never clears them.
 */

/** Kept as it is: renaming it would make phones already in use pull every account record again. */
export const accountCursorKey = (user: ID) => `sync.account:${user}`;

const refusedKey = (user: ID) => `${REFUSED_PREFIX}.account:${user}`;

export const accountRecordSet = (user: ID): RecordSet<AccountKind> => ({ kinds: ACCOUNT_KINDS, cursorKey: accountCursorKey(user), refusedKey: refusedKey(user), isValid: isValidAccountRecord });

export const accountPendingCount = (d: LiftDB): Promise<number> => pendingIn(d, ACCOUNT_KINDS);

/** Pushes this phone's changes, then pulls everything new. Returns how many rows came down. */
export async function syncAccount(d: LiftDB, remote: Remote<AccountKind>, user: ID): Promise<number> {
  return (await replicate(d, accountRecordSet(user), remote)).pulled;
}

/** Empties this phone's account records (on sign-out or account deletion). */
export async function clearAccountRecords(d: LiftDB): Promise<void> {
  await d.syncWrite(async () => {
    for (const k of ACCOUNT_KINDS) await d.recordTable(k).clear();
    await d.settings.where('key').startsWith('sync.account:').delete();
    await d.settings.where('key').startsWith(refusedKey('')).delete();
  });
}
