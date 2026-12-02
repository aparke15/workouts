import { liveQuery } from 'dexie';
import { ACTIVE_PROGRAM, db, getSetting, setSetting } from '../db/db';
import { dropLegacySample } from '../db/legacy';
import { regenerate } from '../db/repo';
import { LIBRARY_FETCHED, readOutbox, storeShared, writeOutbox } from '../db/library';
import { parseSharedEntry, type SharedEntry } from '../domain/library';
import { syncConfigured } from './config';
import { CLIENT_WRITABLE, clearLocalRecords, markAllDirty, pendingCount, syncOnce } from './engine';
import * as sb from './supabase';
import { getSyncStatus, setSyncStatus, type AccountType, type SpaceInfo, type SpaceRole } from './status';

/*
 * When sync runs: on start, when the app comes back to the foreground or back online, every
 * 5 minutes while open, and 2 seconds after a local edit. One run at a time; a request during
 * a run queues exactly one more.
 */

const SPACE_KEY = 'sync.space';
const ACCOUNT_KEY = 'account.type';
const EDIT_DEBOUNCE_MS = 2000;
const PERIODIC_MS = 5 * 60 * 1000;
const MAX_ROUNDS = 3;

let inFlight: Promise<void> | null = null;
const offline = () => navigator.onLine === false;
let again = false;

async function storedSpace(): Promise<SpaceInfo | undefined> {
  const raw = await getSetting(SPACE_KEY);
  if (!raw) return undefined;
  try {
    const s = JSON.parse(raw) as Partial<SpaceInfo>;
    if (typeof s.id !== 'string' || typeof s.name !== 'string') return undefined;
    // Saved before roles existed: it was ours, so we're its trainer. Refreshed from the server on the next sync.
    const role: SpaceRole = s.role === 'client' ? 'client' : 'trainer';
    return { id: s.id, name: s.name, inviteCode: s.inviteCode, inviteExpiresAt: s.inviteExpiresAt, role, personal: s.personal === true, trainerEmail: s.trainerEmail, members: s.members ?? 1 };
  } catch {
    return undefined;
  }
}

async function storeSpace(space: SpaceInfo | undefined): Promise<void> {
  if (space) await setSetting(SPACE_KEY, JSON.stringify(space));
  else await db.settings.delete(SPACE_KEY);
  setSyncStatus({ space });
}

const hasLocalRecords = async () => (await db.programs.count()) > 0;

/**
 * Signed in but this phone isn't in a space yet. Programs made here go to the account's
 * personal space. With nothing here, open the space the account already uses: a trainer's
 * if it has one (it's being trained), else its own.
 */
async function pickSpace(spaces: SpaceInfo[]): Promise<SpaceInfo | undefined> {
  await dropLegacySample(db);
  if (await hasLocalRecords()) {
    const personal = spaces.find((s) => s.personal) ?? (await sb.createSpace('my programs', true));
    await markAllDirty(db);
    await storeSpace(personal);
    return personal;
  }
  const pick = spaces.find((s) => s.role === 'client') ?? spaces.find((s) => s.personal) ?? spaces[0];
  if (pick) await storeSpace(pick);
  return pick;
}

/** After a pull the active program may be gone (or this device may have none yet). */
async function ensureActiveProgram(): Promise<void> {
  const id = await getSetting(ACTIVE_PROGRAM);
  const cur = id ? await db.programs.get(id) : undefined;
  if (cur && cur.deletedAt === undefined) return;
  const pick = (await db.programs.toArray())
    .filter((p) => p.deletedAt === undefined && !p.isTemplate && !p.draft && p.endedAt === undefined)
    .sort((a, b) => b.updatedAt - a.updatedAt)[0];
  if (pick) await setSetting(ACTIVE_PROGRAM, pick.id);
  else if (id) await db.settings.delete(ACTIVE_PROGRAM);
}

function describe(e: unknown): string {
  const m = e instanceof Error ? e.message : String(e);
  return /fetch|network|load failed/i.test(m) ? "couldn't reach the server. it will try again." : m;
}

async function run(): Promise<void> {
  if (!syncConfigured()) {
    setSyncStatus({ phase: 'unconfigured', message: 'sync is not set up in this build' });
    return;
  }
  const user = await sb.currentUser();
  if (!user) {
    setSyncStatus({ phase: 'signed-out', message: 'not signed in', email: undefined, accountType: undefined, space: undefined, spaces: undefined });
    return;
  }
  let space = await storedSpace();
  const cached = await getSetting(ACCOUNT_KEY);
  const accountType = cached === 'trainer' || cached === 'individual' ? cached : undefined;
  setSyncStatus({ email: user.email, space, accountType });
  if (offline()) {
    setSyncStatus(
      space
        ? { phase: 'offline', message: "offline. changes are saved here and will sync when you're back online." }
        : { phase: 'no-space', message: "offline. your programs are saved here and will back up when you're online." },
    );
    return;
  }
  setSyncStatus({ phase: 'syncing', message: 'syncing' });
  try {
    if (!accountType) {
      // It never changes once chosen, so it's fetched until it's known, then kept.
      const t = await sb.myAccountType();
      if (t) await setSetting(ACCOUNT_KEY, t);
      setSyncStatus({ accountType: t });
    }
    const spaces = await sb.mySpaces();
    setSyncStatus({ spaces });
    if (space) {
      const fresh = spaces.find((s) => s.id === space?.id);
      if (!fresh) {
        // Removed from the space (or it was deleted): this phone's copy goes too.
        await clearLocalRecords(db);
        await db.settings.delete(ACTIVE_PROGRAM);
        await storeSpace(undefined);
        space = undefined;
      } else {
        space = fresh;
        await storeSpace(fresh);
      }
    }
    space ??= await pickSpace(spaces);
    if (!space) {
      setSyncStatus({ phase: 'no-space', message: 'signed in' });
      await refreshLibrary().catch((e: unknown) => console.warn('library refresh failed', e));
      return;
    }
    const writable = space.role === 'client' ? CLIENT_WRITABLE : undefined;
    for (let round = 0; round < MAX_ROUNDS; round++) {
      const r = await syncOnce(db, sb.supabaseRemote, space.id, { writable });
      // Remote edits to structure or logs move goals; regenerating is deterministic, so every
      // device lands on the same plans.
      for (const p of r.changedPrograms) await regenerate(p);
      if (r.pulled) await ensureActiveProgram();
      if ((await pendingCount(db)) === 0) break;
    }
    setSyncStatus({ phase: 'idle', message: 'up to date', lastSyncedAt: Date.now() });
    await refreshLibrary().catch((e: unknown) => console.warn('library refresh failed', e));
  } catch (e) {
    console.error('sync failed', e);
    setSyncStatus({ phase: offline() ? 'offline' : 'error', message: describe(e) });
  }
}

/** Runs a sync now, or queues one after the run in progress. */
export function syncNow(): Promise<void> {
  if (inFlight) {
    again = true;
    // Resolve after the queued run too, so callers see the result of their request.
    return inFlight.then(() => inFlight ?? undefined);
  }
  inFlight = run().finally(() => {
    inFlight = null;
    if (again) {
      again = false;
      void syncNow();
    }
  });
  return inFlight;
}

/** Wires up the triggers. Returns a cleanup function. */
export function startSync(): () => void {
  if (!syncConfigured()) return () => {};
  let editTimer: ReturnType<typeof setTimeout> | undefined;
  const pending = liveQuery(() => pendingCount(db)).subscribe((n) => {
    setSyncStatus({ pending: n });
    if (n > 0) {
      clearTimeout(editTimer);
      editTimer = setTimeout(() => void syncNow(), EDIT_DEBOUNCE_MS);
    }
  });
  const offAuth = sb.onAuthChange(() => void syncNow());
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
    offAuth();
    document.removeEventListener('visibilitychange', onVisible);
    window.removeEventListener('online', onOnline);
    window.removeEventListener('offline', onOnline);
  };
}

// ---------- account and space actions ----------

export const signInWithGoogle = () => sb.signInWithGoogle();

export async function signInWithGoogleToken(idToken: string, rawNonce: string): Promise<void> {
  await sb.signInWithGoogleToken(idToken, rawNonce);
  await syncNow();
}

export const sendCode = (email: string, captchaToken?: string) => sb.sendCode(email.trim(), captchaToken);

export async function verifyCode(email: string, code: string, captchaToken?: string): Promise<void> {
  await sb.verifyCode(email.trim(), code.replace(/\s+/g, ''), captchaToken);
  await syncNow();
}

/** Empties this phone: every record and every setting (space, cursors, workout in progress, account type). */
async function forgetEverything(): Promise<void> {
  await clearLocalRecords(db);
  await db.settings.clear();
  setSyncStatus({ space: undefined, spaces: undefined, accountType: undefined });
}

/** Changes on this phone that haven't reached the server. */
export const unsyncedCount = () => pendingCount(db);

/** Signs out and empties this phone; everything else is on the server. Push first. */
export async function signOut(): Promise<void> {
  await syncNow();
  await sb.signOut();
  await forgetEverything();
  await syncNow();
}

/** Deletes the account on the server, then empties this phone. */
export async function deleteAccount(): Promise<void> {
  await sb.deleteAccount();
  await sb.forgetSession();
  await forgetEverything();
  await syncNow();
}

/** The space on this phone, as a trainer's client space or as a client, or an error. */
async function currentSpace(role: SpaceRole): Promise<SpaceInfo> {
  const s = await storedSpace();
  if (!s || s.personal || s.role !== role) throw new Error(role === 'client' ? "you're not training with anyone here" : "this isn't a client's space");
  if (offline()) throw new Error('you need to be online for that');
  return s;
}

/** Client: leaves the trainer (after pushing this phone's logs). The phone goes back to your own programs. */
export async function leaveTrainer(): Promise<void> {
  const s = await currentSpace('client');
  await syncNow();
  await sb.leaveSpace(s.id);
  await clearLocalRecords(db);
  await db.settings.delete(ACTIVE_PROGRAM);
  await storeSpace(undefined);
  await syncNow();
}

/** Trainer: removes the client from the space on this phone. The program stays here. */
export async function removeClient(): Promise<void> {
  const s = await currentSpace('trainer');
  await storeSpace(await sb.removeClient(s.id));
  await syncNow();
}

/** Trainer: a new invite code for the space on this phone. */
export async function newInviteCode(): Promise<void> {
  const s = await currentSpace('trainer');
  await storeSpace(await sb.newInviteCode(s.id));
  await syncNow();
}

/** Trainer: deletes the client space on this phone and everything in it. The phone goes back to your own programs. */
export async function deleteClientSpace(): Promise<void> {
  const s = await currentSpace('trainer');
  await sb.deleteSpace(s.id);
  await clearLocalRecords(db);
  await db.settings.delete(ACTIVE_PROGRAM);
  await storeSpace(undefined);
  await syncNow();
}

/** Picks this account's type, once, right after the first sign-in. */
export async function chooseAccountType(type: AccountType): Promise<void> {
  const stored = await sb.setAccountType(type);
  if (stored) await setSetting(ACCOUNT_KEY, stored);
  setSyncStatus({ accountType: stored });
  await syncNow();
}

/** Loads another space onto this phone, after this phone's changes are safely up. */
export async function switchSpace(space: SpaceInfo): Promise<void> {
  if ((await storedSpace())?.id === space.id) return;
  await syncNow();
  // Programs made here before this phone had a space go to the personal space on that sync.
  if ((await pendingCount(db)) > 0 || (!(await storedSpace()) && (await hasLocalRecords()))) {
    throw new Error("this phone has changes that haven't synced yet. try again when you're online.");
  }
  await clearLocalRecords(db);
  await db.settings.delete(ACTIVE_PROGRAM);
  await storeSpace(space);
  await syncNow();
  await ensureActiveProgram();
}

/** A trainer adds a client: a new space to build their program in, with an invite code to send them. */
export async function addClient(name: string): Promise<SpaceInfo> {
  const space = await sb.createSpace(name.trim());
  await switchSpace(space);
  return space;
}

/** Joins a trainer with the code they sent. */
export async function joinTrainer(code: string): Promise<void> {
  await switchSpace(await sb.joinSpace(code));
}

// ---------- shared exercise library ----------

const LIBRARY_EVERY_MS = 60 * 60 * 1000;

/**
 * Sends queued suggestions, then refreshes this phone's copy of the shared library (at most
 * hourly unless something was sent, or `force`). A suggestion the server refuses (bad input, or
 * over a limit) is dropped; one that fails for any other reason waits for the next sync.
 */
export async function refreshLibrary(force = false): Promise<void> {
  if (!syncConfigured() || offline() || !(await sb.currentUser())) return;
  const outbox = await readOutbox();
  const keep = [];
  for (const c of outbox) {
    try {
      await sb.librarySubmit(c);
    } catch (e) {
      if (!(e instanceof sb.LibraryError) || (e.code !== '22023' && e.code !== '54000')) keep.push(c);
      else console.warn('library suggestion refused', c.name, e.message);
    }
  }
  if (outbox.length) await writeOutbox(keep);
  const last = Number((await getSetting(LIBRARY_FETCHED)) ?? 0);
  if (!force && outbox.length === 0 && Date.now() - last < LIBRARY_EVERY_MS) return;
  const rows = await sb.libraryList();
  await storeShared((rows ?? []).map(parseSharedEntry).filter((x): x is SharedEntry => x !== undefined));
  await setSetting(LIBRARY_FETCHED, String(Date.now()));
}

export const libraryIsAdmin = () => sb.libraryIsAdmin();
export const libraryPending = () => sb.libraryPending();

export async function libraryReview(...args: Parameters<typeof sb.libraryReview>): Promise<void> {
  await sb.libraryReview(...args);
  await refreshLibrary(true);
}

export { getSyncStatus };
