import { GoalConflict, type GoalChoice } from '../db/restoredGoals';
import { acrossTabs } from './acrossTabs';
import { liveQuery } from 'dexie';
import { db, SpaceChanged, spaceIdentity, getSetting, newId, setSetting } from '../db/db';
import { loadProgram, migrateActiveSetting, regenerate } from '../db/repo';
import { type AssignMode, type ProgramEntry } from '../domain/programState';
import type { BodyEntry, ID } from '../domain/types';
import { LIBRARY_FETCHED, readOutbox, storeShared, writeOutbox } from '../db/library';
import { parseSharedEntry, type SharedEntry } from '../domain/library';
import { syncConfigured } from './config';
import { CLIENT_WRITABLE, pendingCount, spaceRecordSet, syncSpace } from './engine';
import { refusedRecords, withFirstPage } from './replicator';
import { assignToSpaces, type AssignResult, type UnconfirmedCopies } from './assign';
import { accountPendingCount, syncAccount } from './account';
import * as backup from './backup';
import type { Backup } from '../domain/backup';
import { sendKept, spaceLifecycle, type SpaceTarget } from './spaceLifecycle';
import { AccountChanged, spaceList } from './spaceList';
import { trainerView, type ClientOverview } from './trainerView';
import * as sb from './supabase';
import { LAST_SYNCED, assignableSpaces, getSyncStatus, setSyncStatus, type AccountType, type SpaceInfo, type SpaceRole, type SyncReview } from './status';

/*
 * When sync runs: on start, when the app comes back to the foreground or back online, every
 * 5 minutes while open, and 2 seconds after a local edit. One run at a time; a request during
 * a run queues exactly one more.
 */

const EDIT_DEBOUNCE_MS = 2000;
const PERIODIC_MS = 5 * 60 * 1000;
/** A space's first load that failed with the phone still online tries again this soon, not at the next periodic run. */
const LOADING_RETRY_MS = 15_000;
let loadingRetry: ReturnType<typeof setTimeout> | undefined;

let inFlight: Promise<void> | null = null;
const offline = () => navigator.onLine === false;
let again = false;

/** Whose list of spaces is held, and which answer sets it (spaceList.ts). */
const listed = spaceList(async () => (offline() ? sb.storedUserId() : (await sb.currentUser())?.id));

/** Which space this phone shows, and what it keeps when that changes (spaceLifecycle.ts). */
const life = spaceLifecycle(db, sb.supabaseSpaces, listed);

/** What a trainer reads of their clients' spaces (trainerView.ts). */
const trainer = trainerView(sb.supabaseTrainer);

function describe(e: unknown): string {
  const m = e instanceof Error ? e.message : String(e);
  return /fetch|network|load failed/i.test(m) ? "couldn't reach the server. it will try again." : m;
}

/** When this account last synced on this phone, as kept across launches (LAST_SYNCED). */
async function storedLastSynced(): Promise<number | undefined> {
  const n = Number(await getSetting(LAST_SYNCED));
  return Number.isFinite(n) && n > 0 ? n : undefined;
}

/** Runs both at once, and throws only once both are over, so neither outlives the sync run. */
async function together<A, B>(a: Promise<A>, b: Promise<B>): Promise<[A, B]> {
  const [x, y] = await Promise.allSettled([a, b]);
  if (x.status === 'rejected') throw x.reason;
  if (y.status === 'rejected') throw y.reason;
  return [x.value, y.value];
}

/** Notes a finished sync; returns its time. */
async function synced(): Promise<number> {
  const t = Date.now();
  await setSetting(LAST_SYNCED, String(t));
  return t;
}

// Capture the session before waiting on another tab. The persisted session
// can change before the auth listener runs, including while IDB is writing.
export function accountGuard(account: string | undefined) {
  const session = listed.session();
  return () => {
    if (session !== listed.session() || account !== getSyncStatus().accountId ||
        (syncConfigured() && sb.storedUserId() !== account)) throw new AccountChanged();
  };
}

interface Confirmation { review: SyncReview; sides: GoalChoice }

export function confirmGoals(review: SyncReview, sides: GoalChoice) {
  return betweenRuns(async () => {
    if (review.session !== listed.session()) throw new AccountChanged();
    if (review.destination !== (await spaceIdentity()).token) throw new SpaceChanged();
    accountGuard(review.account)();
    await run({ review, sides });
  });
}

async function run(confirmation?: Confirmation): Promise<void> {
  if (!syncConfigured()) {
    setSyncStatus({ phase: 'unconfigured', message: 'sync is not set up in this build' });
    return;
  }
  // Renewing an expired session takes many seconds to fail without a connection. Offline it isn't
  // tried, and on opening the app what's on the phone shows meanwhile (App.tsx shows nothing till then).
  let user = sb.storedUser();
  let unreachable: unknown;
  if (!offline()) {
    if (user && getSyncStatus().phase === 'starting') {
      await show(user);
      setSyncStatus({ phase: 'syncing', message: 'syncing' });
    }
    try {
      user = await sb.currentUser();
    } catch (e) {
      // Still stored: it couldn't be renewed now, and may be later. A session the server refused is gone.
      user = sb.storedUser();
      unreachable = e;
    }
  }
  listed.signedIn(user?.id);
  if (!user) {
    setSyncStatus({ phase: 'signed-out', message: 'not signed in', email: undefined, apple: undefined, accountType: undefined, space: undefined, spaces: undefined, lastSyncedAt: undefined });
    return;
  }
  const session = listed.session();
  const checkAccount = accountGuard(user.id);
  if (confirmation && (confirmation.review.account !== user.id || confirmation.review.session !== session)) throw new AccountChanged();
  const { known, origin } = await show(user);
  if (offline()) {
    setSyncStatus(
      known
        ? { phase: 'offline', message: "offline. changes are saved here and will sync when you're back online." }
        : { phase: 'no-space', message: "offline. your programs are saved here and will back up when you're online." },
    );
    return;
  }
  if (unreachable) return failed(unreachable);
  setSyncStatus({ phase: 'syncing', message: 'syncing' });
  let target: Pick<SyncReview, 'destination' | 'space'> | undefined;
  try {
    await life.learnAccountType();
    // Which spaces the account is in, its own records (body weight, settings: they sync whichever
    // space is showing) and the shown space's first page are asked for at once. The page is used
    // only if the server says the space is still the account's; else it's never stored.
    const early = known && !confirmation ? await withFirstPage(db, spaceRecordSet(known.id), sb.supabaseRemote(known.id)) : undefined;
    const [{ space, spaces, destination }] = await together(life.refresh(), syncAccount(db, sb.accountRemote, user.id, checkAccount));
    // Before the shown space is pulled, so what was set aside for it comes back with it.
    await sendKept(db, user.id, spaces, sb.supabaseRemote, checkAccount);
    if (spaces.some((s) => s.role === 'client')) {
      const [bodyShares, checkInShares] = await Promise.all([sb.myBodyShares(), sb.myCheckInShares()]);
      setSyncStatus({ bodyShares, checkInShares });
    }
    if (!space) {
      // No programs anywhere yet; the account's own records are synced all the same.
      setSyncStatus({ phase: 'no-space', message: 'signed in', lastSyncedAt: await synced() });
      await refreshLibrary().catch((e: unknown) => console.warn('library refresh failed', e));
      return;
    }
    // Never reuse a page fetched before a clear and re-entry, even under the same ID.
    if (space.id === known?.id && origin.token !== destination) throw new SpaceChanged();
    target = { destination, space: space.id };
    if (confirmation && confirmation.review.destination !== destination) throw new SpaceChanged();
    await syncSpace(db, early && space.id === known?.id ? early : sb.supabaseRemote(space.id), space.id, {
      destination,
      checkAccount,
      resolution: confirmation && { review: confirmation.review.conflict, sides: confirmation.sides },
      writable: space.role === 'client' ? CLIENT_WRITABLE : undefined,
      async settle(r) {
        // Remote edits to structure or logs move goals; regenerating is deterministic, so every
        // device lands on the same plans.
        for (const p of r.changedPrograms) await regenerate(p);
        // Which program is active is synced with the space, so nothing is picked here. A phone
        // that still has the older per-phone setting turns it into the space's active program.
        if (r.pulled) await migrateActiveSetting();
      },
    });
    setSyncStatus({ phase: 'idle', message: 'up to date', lastSyncedAt: await synced() });
    await refreshLibrary().catch((e: unknown) => console.warn('library refresh failed', e));
  } catch (e) {
    // Nothing went wrong: this run was for an account that has gone. Another follows.
    if (e instanceof AccountChanged) {
      again = true;
      return;
    }
    if (e instanceof GoalConflict && target) {
      if (listed.session() === session && (await spaceIdentity()).token === target.destination) {
        setSyncStatus({ phase: 'error', message: e.message, goalReview: { ...target, conflict: e, account: user.id, session } });
      } else {
        // The old review cannot be applied. Refresh the current destination.
        again = true;
      }
      return;
    }
    // The shown space changed under this run (a switch in another tab, a refresh that rewrote
    // the marker): run again for the new one. An unchanged identity is a real error, not retried.
    if (e instanceof SpaceChanged && (await spaceIdentity()).token !== origin.token) {
      again = true;
      return;
    }
    failed(e);
  }
}

/** Shows what this phone holds for `user`: the space, the account type and when it last synced. */
async function show(user: sb.User) {
  listed.signedIn(user.id);
  await life.claim(user.id);
  const { known, origin } = await db.transaction('r', db.settings, async () => ({
    known: await life.shown(), origin: await spaceIdentity(),
  }));
  setSyncStatus({ email: user.email, apple: user.apple, space: known, accountType: await life.accountType(), lastSyncedAt: getSyncStatus().lastSyncedAt ?? (await storedLastSynced()) });
  return { known, origin };
}

/** Says why a run failed. What's on the phone stays usable, and a later run tries again. */
function failed(e: unknown): void {
  setSyncStatus({ goalReview: undefined });
  console.error('sync failed', e);
  setSyncStatus({ phase: offline() ? 'offline' : 'error', message: describe(e) });
  // Cut off partway through a first load: the space can't be used until it's done. Coming
  // back online starts a run anyway; a failure while still online would otherwise wait.
  if (db.loading && !offline()) {
    clearTimeout(loadingRetry);
    loadingRetry = setTimeout(() => void syncNow(), LOADING_RETRY_MS);
  }
}

/** Runs a sync now, or queues one after the run in progress. */
export function syncNow(): Promise<void> {
  if (inFlight) {
    again = true;
    // Resolve after the queued run too, so callers see the result of their request.
    return inFlight.then(() => inFlight ?? undefined);
  }
  inFlight = acrossTabs(() => run()).finally(() => {
    inFlight = null;
    if (again) {
      again = false;
      void syncNow();
    }
  });
  return inFlight;
}

/**
 * Runs `fn` between sync runs: none is in flight while it does, and one asked for meanwhile
 * starts after it. For changing the shown space: a run already under way would otherwise
 * settle the space it read before the change, and store that one over it.
 */
async function betweenRuns<T>(fn: () => Promise<T>): Promise<T> {
  while (inFlight) await inFlight;
  const p = acrossTabs(fn);
  inFlight = p.then(
    () => undefined,
    () => undefined,
  );
  void inFlight.then(() => {
    inFlight = null;
    if (again) {
      again = false;
      void syncNow();
    }
  });
  return p;
}

/** Wires up the triggers. Returns a cleanup function. */
export function startSync(): () => void {
  if (!syncConfigured()) return () => {};
  let editTimer: ReturnType<typeof setTimeout> | undefined;
  const pending = liveQuery(async () => (await pendingCount(db)) + (await accountPendingCount(db))).subscribe((n) => {
    setSyncStatus({ pending: n });
    if (n > 0) {
      clearTimeout(editTimer);
      editTimer = setTimeout(() => void syncNow(), EDIT_DEBOUNCE_MS);
    }
  });
  const refused = liveQuery(() => refusedRecords(db)).subscribe((r) => setSyncStatus({ refused: r }));
  // Another tab can complete onboarding after this tab already saw an
  // unconfigured account. Re-read the current session before showing it.
  const account = liveQuery(() => life.accountType()).subscribe((type) => {
    if (type && getSyncStatus().accountType === null) void syncNow();
  });
  // Another tab can switch spaces. The screens read the new one's records at once, so whose they
  // are and who may change them can't wait for this tab's next sync.
  const shown = liveQuery(() => life.shown()).subscribe((space) => {
    if (getSyncStatus().email) setSyncStatus({ space });
  });
  const offAuth = sb.onAuthChange((user) => {
    listed.signedIn(user);
    void syncNow();
  });
  const onVisible = () => document.visibilityState === 'visible' && void syncNow();
  const onOnline = () => void syncNow();
  const timer = setInterval(() => document.visibilityState === 'visible' && void syncNow(), PERIODIC_MS);
  document.addEventListener('visibilitychange', onVisible);
  window.addEventListener('online', onOnline);
  window.addEventListener('offline', onOnline);
  void syncNow();
  return () => {
    clearTimeout(editTimer);
    clearInterval(timer);
    pending.unsubscribe();
    refused.unsubscribe();
    account.unsubscribe();
    shown.unsubscribe();
    offAuth();
    document.removeEventListener('visibilitychange', onVisible);
    window.removeEventListener('online', onOnline);
    window.removeEventListener('offline', onOnline);
  };
}

// ---------- account and space actions ----------

export const signInWithGoogle = () => sb.signInWithGoogle();

export const signInWithApple = () => sb.signInWithApple();

export async function signInWithGoogleToken(idToken: string, rawNonce: string): Promise<void> {
  await sb.signInWithGoogleToken(idToken, rawNonce);
  await syncNow();
}

export const sendCode = (email: string, captchaToken?: string) => sb.sendCode(email.trim(), captchaToken);

export async function verifyCode(email: string, code: string, captchaToken?: string): Promise<void> {
  await sb.verifyCode(email.trim(), code.replace(/\s+/g, ''), captchaToken);
  await syncNow();
}

/** Changes on this phone that haven't reached the server. */
export const unsyncedCount = async () => (await pendingCount(db)) + (await accountPendingCount(db));

/** Signs out and empties this phone; everything else is on the server. Push first. */
export async function signOut(): Promise<void> {
  const { accountId } = getSyncStatus();
  await syncNow();
  await betweenRuns(async () => {
    // Someone else may have signed in meanwhile, in another tab. With nobody signed in, what the
    // last account left here still goes.
    const now = sb.storedUserId();
    if (now && now !== accountId) throw new AccountChanged();
    await sb.signOut();
    await life.forget();
  });
  await syncNow();
}

/** Deletes the account on the server, then empties this phone. */
export async function deleteAccount(): Promise<void> {
  const { accountId } = getSyncStatus();
  const checkAccount = accountGuard(accountId);
  await betweenRuns(async () => {
    checkAccount();
    await sb.deleteAccount();
    await sb.forgetSession();
    await life.forget(accountId);
  });
  await syncNow();
}

/** The space on this phone, as a trainer's client space or as a client, or an error. */
async function currentSpace(role: SpaceRole): Promise<SpaceInfo> {
  // The one on screen, before another tab's switch can change it.
  const onScreen = getSyncStatus().space?.id;
  const s = await life.shownAs(role);
  if (s.id !== onScreen) throw new SpaceChanged();
  if (offline()) throw new Error('you need to be online for that');
  return s;
}

// Bind the rendered choice before waiting for sync or another tab's lock.
async function changeMembership(id: ID, role: SpaceRole, act: (target: SpaceTarget) => Promise<void>): Promise<void> {
  const current = await spaceIdentity();
  if (current.id !== id || current.role !== role || current.personal || getSyncStatus().space?.id !== id) throw new SpaceChanged();
  if (offline()) throw new Error('you need to be online for that');
  // A client sends outstanding logs before leaving; `leave` refuses if there are more by then.
  if (role === 'client') await syncNow();
  await betweenRuns(async () => {
    if (offline()) throw new Error('you need to be online for that');
    if (getSyncStatus().space?.id !== id) throw new SpaceChanged();
    await act({ id, token: current.token });
  }).catch((e: unknown) => {
    // The server may have done it even so (the answer was lost): the sync settles which, sends
    // what a leave was refused for, and ends the hold a failed one leaves on the space.
    if (!(e instanceof SpaceChanged)) void syncNow();
    throw e;
  });
  await syncNow();
}

export const leaveTrainer = (id: ID) => changeMembership(id, 'client', life.leave);
export const removeClient = (id: ID) => changeMembership(id, 'trainer', life.removeClient);
export const newInviteCode = (id: ID) => changeMembership(id, 'trainer', life.newInviteCode);
export const deleteClientSpace = (id: ID) => changeMembership(id, 'trainer', life.deleteShown);

/** Picks this account's type, once, right after the first sign-in. */
export async function chooseAccountType(type: AccountType): Promise<void> {
  await life.chooseAccountType(type);
  await syncNow();
}

/**
 * Loads another space onto this phone, after this phone's changes are safely up. Not offline:
 * the shown space would go and the other couldn't load.
 */
export async function switchSpace(space: SpaceInfo, checkAccount = accountGuard(getSyncStatus().accountId)): Promise<void> {
  if ((await life.shown())?.id === space.id) return;
  const online = () => {
    if (offline()) throw new Error('you need to be online for that');
  };
  online();
  let loaded!: Promise<void>;
  await betweenRuns(async () => {
    // After any run in progress, so an edit made meanwhile is counted. With nothing waiting to go
    // up, the old space needn't sync first; switchTo refuses if something is by the time it clears.
    if (!(await life.shown()) || (await unsyncedCount()) > 0) await run();
    online();
    // Another tab may have signed out while this one waited: the space isn't the next account's.
    checkAccount();
    await life.switchTo(space);
    // The new space's sync, as the one run after this: any asked for meanwhile is the same run.
    loaded = syncNow();
  });
  await loaded;
  await migrateActiveSetting();
}

/**
 * Opens this account's own programs. An account that has only ever worked in a trainer's or a
 * client's space has no personal space yet: it's made now (the server makes at most one).
 */
export async function openMyPrograms(): Promise<void> {
  const checkAccount = accountGuard(getSyncStatus().accountId);
  await switchSpace(await life.personalSpace(getSyncStatus().spaces ?? []), checkAccount);
}

/** A trainer adds a client: a new space to build their program in, with an invite code to send them. */
export async function addClient(name: string): Promise<SpaceInfo> {
  const checkAccount = accountGuard(getSyncStatus().accountId);
  const space = await life.createClientSpace(name);
  await switchSpace(space, checkAccount);
  return space;
}

/** Joins a trainer with the code they sent. */
export async function joinTrainer(code: string): Promise<void> {
  const checkAccount = accountGuard(getSyncStatus().accountId);
  await switchSpace(await life.joinTrainer(code), checkAccount);
}

// ---------- sharing body weight ----------

/** A client shares (or stops sharing) their body weight with the trainer of the space on this phone. */
export async function setBodyShare(on: boolean): Promise<void> {
  const s = await currentSpace('client');
  await sb.setBodyShare(s.id, on);
  setSyncStatus({ bodyShares: await sb.myBodyShares() });
}

/** A client shares (or stops sharing) their weekly check-ins with the trainer of the space on this phone. */
export async function setCheckInShare(on: boolean): Promise<void> {
  const s = await currentSpace('client');
  await sb.setCheckInShare(s.id, on);
  setSyncStatus({ checkInShares: await sb.myCheckInShares() });
}

/** For a trainer on a client's space: the client's weigh-ins, if they share them. */
export async function clientBodyEntries(): Promise<BodyEntry[]> {
  const s = await currentSpace('trainer');
  return trainer.bodyEntries(s.id);
}

// ---------- assigning programs ----------

/** Every program in a client's space with its state, read without loading the space (see entriesOf). */
export const clientPrograms = (space: ID): Promise<ProgramEntry[]> => trainer.programs(space);

// ---------- clients at a glance ----------

export type { ClientOverview };

/** The spaces this trainer trains: every client, whichever space the phone is showing. */
export const clientSpaces = (): SpaceInfo[] => (getSyncStatus().spaces ?? []).filter((x) => x.role === 'trainer' && !x.personal);

/** What a caller of clientOverview hears before every card is in. */
export interface OverviewProgress {
  /** Who the clients are, once that's settled: the cards to come. */
  clients(spaces: SpaceInfo[]): void;
  card(card: ClientOverview): void;
}

/**
 * Asks which spaces there are and settles what the phone shows against the answer, as a sync
 * would: the shown space may have been deleted, or its client may have joined. Left to a later
 * sync, whatever was made in a deleted space meanwhile would be erased with it.
 */
async function refreshClientList(): Promise<void> {
  const { id: shown, token } = await spaceIdentity();
  const answer = await listed.ask(() => sb.mySpaces());
  if (!answer.newest() || !(await life.differs(answer.spaces))) return;
  await betweenRuns(async () => {
    // A run that asked since has settled a newer list; a switch since makes this one out of date.
    if (answer.newest() && (await spaceIdentity()).token === token) await life.settle(answer.spaces, token);
  });
  // A space entered in its place has yet to be pulled.
  if ((await life.shown())?.id !== shown) void syncNow();
}

/**
 * Every client at a glance (trainerView.ts), read without loading their spaces. Asks only which
 * spaces there are first, so who has joined and new clients are the server's now; if that fails,
 * the last known ones. No whole sync, except that the cards are read from the server, so space
 * records waiting on this phone go up before them. Offline, the last known clients come back at
 * once, without summaries. Aborting `signal` stops the cards, not the list: what that says about
 * the shown space counts whether or not anyone is still looking. A change of account drops both.
 */
export async function clientOverview(now = Date.now(), progress?: OverviewProgress, signal?: AbortSignal): Promise<ClientOverview[]> {
  await listed.check();
  const session = listed.session();
  const gone = () => !!signal?.aborted || listed.session() !== session;
  if (syncConfigured() && !offline()) {
    try {
      if ((await pendingCount(db)) > 0) await syncNow();
    } catch (e) {
      console.warn("waiting changes couldn't be sent first", e);
    }
    try {
      await refreshClientList();
    } catch (e) {
      console.warn('client list unavailable', e);
    }
  }
  if (gone()) return [];
  const spaces = clientSpaces();
  progress?.clients(spaces);
  // Offline nothing can be read, and trying takes seconds of retries.
  if (offline()) {
    return spaces.map((space) => {
      progress?.card({ space });
      return { space };
    });
  }
  const cards = await trainer.overview(spaces, now, (card) => {
    if (!gone()) progress?.card(card);
  });
  return gone() ? [] : cards;
}

export type { AssignMode, AssignResult };

/** Kept until the page reloads, so a retry after closing the sheet doesn't make a second copy either. */
const unconfirmedCopies: UnconfirmedCopies = new Map();

/**
 * A trainer gives clients a copy of a program on this phone: built fresh (new ids, as of week 1,
 * no logs, no tags) and sent straight to each client's space (sync/assign.ts). Nothing on this
 * phone changes. The program record goes last, so a copy that's cut off partway never shows up
 * as a program; its state after that, within the program's type (strength, cardio, mobility):
 *   activate  it's their current program of that type; the one it replaces becomes inactive.
 *   next      it starts when their current program of that type ends (replacing anything
 *             queued there). A client with none of that type gets it as current instead.
 *   inactive  it waits under inactive until someone starts it.
 * Throws only when nothing can be tried (offline, not your clients, no program); a client that
 * fails is in `failed` and the rest still get theirs. Trying a failed one again sends the same copy,
 * so it never ends up with two. `onDone` hears about each client as it finishes.
 */
export async function assignProgram(
  programId: ID,
  spaceIds: ID[],
  opts: { name: string; keepWeights: boolean; mode?: AssignMode },
  onDone?: (space: ID, error?: string) => void,
): Promise<AssignResult> {
  if (!syncConfigured()) throw new Error('sync is not set up in this build');
  if (offline()) throw new Error("you're offline. assigning needs a connection.");
  const allowed = new Set(assignableSpaces(getSyncStatus()).map((s) => s.id));
  if (spaceIds.length === 0 || spaceIds.some((id) => !allowed.has(id))) throw new Error('pick one of your clients');
  const src = await loadProgram(programId);
  if (!src) throw new Error('program not found');
  return assignToSpaces(src, spaceIds, { ...opts, mode: opts.mode ?? 'inactive', now: Date.now, newId, unconfirmed: unconfirmedCopies }, { remote: sb.supabaseRemote, programsOf: clientPrograms }, onDone);
}

// ---------- shared exercise library ----------

const LIBRARY_EVERY_MS = 60 * 60 * 1000;

/**
 * Sends queued suggestions, then refreshes this phone's copy of the shared library (at most
 * hourly unless something was sent, or `force`). A suggestion the server refuses (bad input, or
 * over a limit) is dropped; one that fails for any other reason waits for the next sync.
 */
export async function refreshLibrary(force = false): Promise<void> {
  if (!syncConfigured() || offline()) return;
  const user = await sb.currentUser();
  if (!user) return;
  const checkAccount = accountGuard(user.id);
  const outbox = await readOutbox();
  const settled = new Set<string>();
  for (const c of outbox) {
    checkAccount();
    try {
      await sb.librarySubmit(c);
    } catch (e) {
      if (!(e instanceof sb.LibraryError) || (e.code !== '22023' && e.code !== '54000')) {
        // An answer from the server has a code; none came. Each of the others could take as long
        // to fail again, with the other tabs waiting.
        if (!(e instanceof sb.LibraryError) || !e.code) break;
        continue;
      }
      console.warn('library suggestion refused', c.name, e.message);
    }
    settled.add(JSON.stringify(c));
  }
  // Only what's settled goes: another tab may have queued more meanwhile, or signed out.
  if (settled.size) {
    await db.transaction('rw', db.settings, async () => writeOutbox((await readOutbox()).filter((c) => !settled.has(JSON.stringify(c)))));
  }
  const last = Number((await getSetting(LIBRARY_FETCHED)) ?? 0);
  if (!force && outbox.length === 0 && Date.now() - last < LIBRARY_EVERY_MS) return;
  const rows = await sb.libraryList();
  checkAccount();
  await storeShared((rows ?? []).map(parseSharedEntry).filter((x): x is SharedEntry => x !== undefined));
  await setSetting(LIBRARY_FETCHED, String(Date.now()));
}

export const libraryIsAdmin = () => sb.libraryIsAdmin();
export const libraryPending = () => sb.libraryPending();
/** What everyone has now, for an admin to withdraw from. Fresh, not this phone's copy. */
export const libraryApproved = async (): Promise<SharedEntry[]> =>
  ((await sb.libraryList()) ?? []).map(parseSharedEntry).filter((x): x is SharedEntry => x?.status === 'approved');

export async function libraryReview(...args: Parameters<typeof sb.libraryReview>): Promise<void> {
  await sb.libraryReview(...args);
  await refreshLibrary(true);
}

// ---------- backups ----------

/**
 * Makes a backup: from the server when signed in and online (every space this account is in,
 * see sync/backup.ts), else from this phone (`source: 'phone'`, holding only the shown space).
 * If the server can't be reached partway, it falls back to this phone too. Throws if the account
 * or its spaces change meanwhile.
 */
export async function makeBackup(opts: backup.SnapshotOptions = {}): Promise<Backup> {
  // Before asking who is signed in: renewing an expired session takes many seconds to fail offline.
  if (!syncConfigured() || offline()) return backup.phoneSnapshot(db);
  let checkAccount = () => {};
  try {
    const user = await sb.currentUser();
    if (!user) return backup.phoneSnapshot(db);
    listed.signedIn(user.id);
    checkAccount = accountGuard(user.id);
    return await backup.serverSnapshot(db, { user: user.id, spaces: sb.mySpaces, remote: sb.supabaseRemote, account: sb.accountRemote, checkAccount }, opts);
  } catch (e) {
    if (e instanceof AccountChanged || e instanceof backup.SpacesChanged || (e instanceof DOMException && e.name === 'AbortError')) throw e;
    // Signed out in another tab, say: the phone is empty by now, or someone else's.
    checkAccount();
    console.warn('backup from the server failed; using this phone', e);
    return backup.phoneSnapshot(db);
  }
}

export { getSyncStatus };
