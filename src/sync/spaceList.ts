import type { ID } from '../domain/types';
import { getSyncStatus, setSyncStatus, type SpaceInfo } from './status';

/*
 * The list of spaces held in memory (SyncStatus.spaces): whose it is, and which answer gets to
 * set it. A sync and the clients overview both ask for it, so both ask through here: an answer
 * for an account that has since gone is dropped, and an older one never replaces a newer one.
 */

/** The account changed while something was being asked for. */
export class AccountChanged extends Error {
  constructor() {
    super('the account changed meanwhile');
  }
}

export interface Answer {
  /** The list to act on: this answer's, or a newer one already set. */
  spaces: SpaceInfo[];
  /** Whether this answer is still the one that's set, for the same account. */
  newest(): boolean;
}

export function spaceList(account: () => Promise<ID | undefined>) {
  let owner: ID | undefined;
  /** Counts changes of account: A, signed out, A again is two more. */
  let session = 0;
  let asked = 0;
  let set = 0;

  /** `id` is who is signed in now. Another account's list goes at once. */
  function signedIn(id: ID | undefined): void {
    if (id === owner) return;
    owner = id;
    session++;
    setSyncStatus({ accountId: id, spaces: undefined, bodyShares: undefined, checkInShares: undefined });
  }

  /** Looks up who is signed in: a change may not have been announced yet. */
  async function check(): Promise<void> {
    // Offline with a session that needs renewing, it can't say: carry on as the same account.
    signedIn(await account().catch(() => owner));
  }

  return {
    signedIn,
    check,
    session: () => session,
    /**
     * Asks for the list with `request` and sets it, unless a newer answer is set already. Whoever
     * asked may have stopped looking: what the list says still counts. Throws AccountChanged if
     * the account changed on the way.
     */
    async ask(request: () => Promise<SpaceInfo[]>): Promise<Answer> {
      await check();
      const from = session;
      const turn = ++asked;
      const spaces = await request();
      await check();
      if (session !== from) throw new AccountChanged();
      if (turn > set) {
        set = turn;
        setSyncStatus({ spaces });
      }
      return { spaces: getSyncStatus().spaces ?? spaces, newest: () => set === turn && session === from };
    },
  };
}

export type SpaceList = ReturnType<typeof spaceList>;
