import { ACCOUNT_KINDS, type AccountKind, type LiftDB } from '../db/db';
import type { ID } from '../domain/types';
import { isValidAccountRecord } from '../domain/validate';
import { REFUSED_PREFIX, pendingIn, replicate, type RecordSet, type Remote } from './replicator';

/*
 * Account records (body weight, settings, saved timers): synced by the same replicator as a
 * space (replicator.ts), against the account's rows instead of a space's. They sync whichever
 * space the phone shows, and switching spaces never clears them (spaceLifecycle.ts).
 */

/** Kept as it is: renaming it would make phones already in use pull every account record again. */
export const ACCOUNT_CURSOR = 'sync.account:';
export const accountCursorKey = (user: ID) => ACCOUNT_CURSOR + user;

const refusedKey = (user: ID) => `${REFUSED_PREFIX}.account:${user}`;

export const accountRecordSet = (user: ID): RecordSet<AccountKind> => ({ kinds: ACCOUNT_KINDS, cursorKey: accountCursorKey(user), refusedKey: refusedKey(user), isValid: isValidAccountRecord });

export const accountPendingCount = (d: LiftDB): Promise<number> => pendingIn(d, ACCOUNT_KINDS);

/**
 * Pushes this phone's changes, then pulls everything new. Returns how many rows came down.
 * `checkAccount` throws once `user` is no longer the one signed in: requests go out as whoever is.
 */
export async function syncAccount(d: LiftDB, remote: Remote<AccountKind>, user: ID, checkAccount?: () => void): Promise<number> {
  return (await replicate(d, { ...accountRecordSet(user), checkDestination: async () => checkAccount?.() }, remote)).pulled;
}
