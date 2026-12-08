import { liveQuery } from 'dexie';
import { db, getSetting, newId, setSetting } from '../db/db';
import { loadProgram, migrateActiveSetting, regenerate } from '../db/repo';
import { entriesOf, type AssignMode, type ProgramEntry } from '../domain/programState';
import { isValidAccountRecord, isValidRecord } from '../domain/validate';
import type { BodyEntry, CheckIn, Day, Exercise, ExerciseNote, ID, NoteReply, Program, ProgramState, SetLog, Workout } from '../domain/types';
import { OVERVIEW_WEEKS, summarizeClient, type ClientSummary } from '../domain/clients';
import { latestCheckIn, previousWeekKey, weekStartKey } from '../domain/checkIns';
import { LIBRARY_FETCHED, readOutbox, storeShared, writeOutbox } from '../db/library';
import { parseSharedEntry, type SharedEntry } from '../domain/library';
import { syncConfigured } from './config';
import { CLIENT_WRITABLE, pendingCount, syncOnce } from './engine';
import { refusedRecords } from './replicator';
import { assignToSpaces, type AssignResult } from './assign';
import { accountPendingCount, syncAccount } from './account';
import * as backup from './backup';
import type { Backup } from '../domain/backup';
import { spaceLifecycle } from './spaceLifecycle';
import * as sb from './supabase';
import { LAST_SYNCED, assignableSpaces, getSyncStatus, setSyncStatus, type AccountType, type SpaceInfo, type SpaceRole } from './status';

/*
 * When sync runs: on start, when the app comes back to the foreground or back online, every
 * 5 minutes while open, and 2 seconds after a local edit. One run at a time; a request during
 * a run queues exactly one more.
 */

const EDIT_DEBOUNCE_MS = 2000;
const PERIODIC_MS = 5 * 60 * 1000;
const MAX_ROUNDS = 3;

let inFlight: Promise<void> | null = null;
const offline = () => navigator.onLine === false;
let again = false;

/** Which space this phone shows, and what it keeps when that changes (spaceLifecycle.ts). */
const life = spaceLifecycle(db, sb.supabaseSpaces);

/**
 * After a pull: which program is active is synced with the space now, so nothing is picked here.
 * A phone that still has the older per-phone setting turns it into the space's active program.
 */
async function ensureActiveProgram(): Promise<void> {
  await migrateActiveSetting();
}

function describe(e: unknown): string {
  const m = e instanceof Error ? e.message : String(e);
  return /fetch|network|load failed/i.test(m) ? "couldn't reach the server. it will try again." : m;
}

/** When this account last synced on this phone, as kept across launches (LAST_SYNCED). */
async function storedLastSynced(): Promise<number | undefined> {
  const n = Number(await getSetting(LAST_SYNCED));
  return Number.isFinite(n) && n > 0 ? n : undefined;
}

/** Notes a finished sync; returns its time. */
async function synced(): Promise<number> {
  const t = Date.now();
  await setSetting(LAST_SYNCED, String(t));
  return t;
}

async function run(): Promise<void> {
  if (!syncConfigured()) {
    setSyncStatus({ phase: 'unconfigured', message: 'sync is not set up in this build' });
    return;
  }
  const user = await sb.currentUser();
  if (!user) {
    setSyncStatus({ phase: 'signed-out', message: 'not signed in', email: undefined, accountType: undefined, space: undefined, spaces: undefined, lastSyncedAt: undefined });
    return;
  }
  const known = await life.shown();
  setSyncStatus({ email: user.email, space: known, accountType: await life.accountType(), lastSyncedAt: getSyncStatus().lastSyncedAt ?? (await storedLastSynced()) });
  if (offline()) {
    setSyncStatus(
      known
        ? { phase: 'offline', message: "offline. changes are saved here and will sync when you're back online." }
        : { phase: 'no-space', message: "offline. your programs are saved here and will back up when you're online." },
    );
    return;
  }
  setSyncStatus({ phase: 'syncing', message: 'syncing' });
  try {
    await life.learnAccountType();
    const { space, spaces } = await life.refresh();
    // The account's own records (body weight, settings) sync whichever space is showing.
    await syncAccount(db, sb.accountRemote, user.id);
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
    const writable = space.role === 'client' ? CLIENT_WRITABLE : undefined;
    for (let round = 0; round < MAX_ROUNDS; round++) {
      const r = await syncOnce(db, sb.supabaseRemote(space.id), space.id, { writable });
      // Remote edits to structure or logs move goals; regenerating is deterministic, so every
      // device lands on the same plans.
      for (const p of r.changedPrograms) await regenerate(p);
      if (r.pulled) await ensureActiveProgram();
      if ((await pendingCount(db)) === 0) break;
    }
    setSyncStatus({ phase: 'idle', message: 'up to date', lastSyncedAt: await synced() });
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
  const pending = liveQuery(async () => (await pendingCount(db)) + (await accountPendingCount(db))).subscribe((n) => {
    setSyncStatus({ pending: n });
    if (n > 0) {
      clearTimeout(editTimer);
      editTimer = setTimeout(() => void syncNow(), EDIT_DEBOUNCE_MS);
    }
  });
  const refused = liveQuery(() => refusedRecords(db)).subscribe((r) => setSyncStatus({ refused: r }));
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
    refused.unsubscribe();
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

/** Changes on this phone that haven't reached the server. */
export const unsyncedCount = async () => (await pendingCount(db)) + (await accountPendingCount(db));

/** Signs out and empties this phone; everything else is on the server. Push first. */
export async function signOut(): Promise<void> {
  await syncNow();
  await sb.signOut();
  await life.forget();
  await syncNow();
}

/** Deletes the account on the server, then empties this phone. */
export async function deleteAccount(): Promise<void> {
  await sb.deleteAccount();
  await sb.forgetSession();
  await life.forget();
  await syncNow();
}

/** The space on this phone, as a trainer's client space or as a client, or an error. */
async function currentSpace(role: SpaceRole): Promise<SpaceInfo> {
  const s = await life.shownAs(role);
  if (offline()) throw new Error('you need to be online for that');
  return s;
}

/** Client: leaves the trainer (after pushing this phone's logs). The phone goes back to your own programs. */
export async function leaveTrainer(): Promise<void> {
  await currentSpace('client');
  await syncNow();
  await life.leave();
  await syncNow();
}

/** Trainer: removes the client from the space on this phone. The program stays here. */
export async function removeClient(): Promise<void> {
  await currentSpace('trainer');
  await life.removeClient();
  await syncNow();
}

/** Trainer: a new invite code for the space on this phone. */
export async function newInviteCode(): Promise<void> {
  await currentSpace('trainer');
  await life.newInviteCode();
  await syncNow();
}

/** Trainer: deletes the client space on this phone and everything in it. The phone goes back to your own programs. */
export async function deleteClientSpace(): Promise<void> {
  await currentSpace('trainer');
  await life.deleteShown();
  await syncNow();
}

/** Picks this account's type, once, right after the first sign-in. */
export async function chooseAccountType(type: AccountType): Promise<void> {
  await life.chooseAccountType(type);
  await syncNow();
}

/** Loads another space onto this phone, after this phone's changes are safely up. */
export async function switchSpace(space: SpaceInfo): Promise<void> {
  if ((await life.shown())?.id === space.id) return;
  await syncNow();
  await life.switchTo(space);
  await syncNow();
  await ensureActiveProgram();
}

/**
 * Opens this account's own programs. An account that has only ever worked in a trainer's or a
 * client's space has no personal space yet: it's made now (the server makes at most one).
 */
export async function openMyPrograms(): Promise<void> {
  await switchSpace(await life.personalSpace(getSyncStatus().spaces ?? []));
}

/** A trainer adds a client: a new space to build their program in, with an invite code to send them. */
export async function addClient(name: string): Promise<SpaceInfo> {
  const space = await life.createClientSpace(name);
  await switchSpace(space);
  return space;
}

/** Joins a trainer with the code they sent. */
export async function joinTrainer(code: string): Promise<void> {
  await switchSpace(await life.joinTrainer(code));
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
  return (await sb.sharedBodyEntries(s.id)).map((r) => r.data).filter((d): d is BodyEntry => isValidAccountRecord('bodyEntries', d));
}

// ---------- assigning programs ----------

/** Every program in a client's space with its state, read without loading the space (see entriesOf). */
export async function clientPrograms(space: ID): Promise<ProgramEntry[]> {
  const rows = (await sb.spaceRecords(space, ['programs', 'programStates'])).filter((r) => isValidRecord(r.kind, r.data));
  const of = <T,>(kind: string) => rows.filter((r) => r.kind === kind).map((r) => r.data as T);
  return entriesOf(of<Program>('programs'), of<ProgramState>('programStates'));
}

// ---------- clients at a glance ----------

export interface ClientOverview {
  space: SpaceInfo;
  /** Missing if their space couldn't be read. */
  summary?: ClientSummary;
  /** This week's check-in, else last week's. 'not shared': the client doesn't share check-ins with you. Missing: couldn't tell. */
  checkIn?: { c: CheckIn; thisWeek: boolean } | 'none' | 'not shared';
}

/** Every client's shared check-ins from the last two weeks, by space, in one call. Clients missing from the map don't share. */
async function sharedCheckInsBySpace(now: number): Promise<Map<ID, CheckIn[]>> {
  const out = new Map<ID, CheckIn[]>();
  for (const r of await sb.sharedCheckIns(previousWeekKey(weekStartKey(now)))) {
    const list = out.get(r.space_id) ?? [];
    if (r.id !== null && isValidAccountRecord('checkIns', r.data)) list.push(r.data as CheckIn);
    out.set(r.space_id, list);
  }
  return out;
}

/** The spaces this trainer trains: every client, whichever space the phone is showing. */
export const clientSpaces = (): SpaceInfo[] => (getSyncStatus().spaces ?? []).filter((x) => x.role === 'trainer' && !x.personal);

/**
 * Reads each client's space (programs, plus the last few weeks of workouts and logged sets)
 * without loading it, and sums it up. A few at a time; one that fails comes back without a summary.
 */
export async function clientOverview(now = Date.now()): Promise<ClientOverview[]> {
  const since = now - (OVERVIEW_WEEKS + 1) * 7 * 86400_000;
  // One call for everyone's check-ins; if it fails, the cards just go without them.
  const checkIns = sharedCheckInsBySpace(now).catch((e: unknown) => {
    console.warn('check-ins unavailable', e);
    return undefined;
  });
  const read = async (space: SpaceInfo): Promise<ClientOverview> => {
    try {
      const [plan, recent] = await Promise.all([
        sb.spaceRecords(space.id, ['programs', 'programStates', 'days', 'exercises']),
        sb.spaceRecords(space.id, ['workouts', 'setLogs', 'exerciseNotes', 'noteReplies'], since),
      ]);
      const of = <T,>(kind: string) => [...plan, ...recent].filter((r) => r.kind === kind && isValidRecord(r.kind, r.data)).map((r) => r.data as T);
      const summary = summarizeClient(
        {
          programs: of<Program>('programs'),
          states: of<ProgramState>('programStates'),
          days: of<Day>('days'),
          exercises: of<Exercise>('exercises'),
          workouts: of<Workout>('workouts'),
          logs: of<SetLog>('setLogs'),
          notes: of<ExerciseNote>('exerciseNotes'),
          replies: of<NoteReply>('noteReplies'),
        },
        now,
      );
      return { space, summary };
    } catch {
      return { space };
    }
  };
  const spaces = clientSpaces();
  const out: ClientOverview[] = [];
  for (let i = 0; i < spaces.length; i += 4) out.push(...(await Promise.all(spaces.slice(i, i + 4).map(read))));
  const shared = await checkIns;
  if (!shared) return out;
  return out.map((o) => {
    const list = shared.get(o.space.id);
    return { ...o, checkIn: list === undefined ? 'not shared' : (latestCheckIn(list, now) ?? 'none') };
  });
}

export type { AssignMode, AssignResult };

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
 * fails is in `failed` and the rest still get theirs. `onDone` hears about each client as it finishes.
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
  return assignToSpaces(src, spaceIds, { ...opts, mode: opts.mode ?? 'inactive', now: Date.now, newId }, { remote: sb.supabaseRemote, programsOf: clientPrograms }, onDone);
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

// ---------- backups ----------

/**
 * Makes a backup: from the server when signed in and online (every space this account is in,
 * see sync/backup.ts), else from this phone (`source: 'phone'`, holding only the shown space).
 * If the server can't be reached partway, it falls back to this phone too.
 */
export async function makeBackup(opts: backup.SnapshotOptions = {}): Promise<Backup> {
  if (!syncConfigured() || !(await sb.currentUser())) return backup.phoneSnapshot(db);
  const shown = await life.shown();
  if (offline()) return backup.phoneSnapshot(db, shown);
  try {
    const spaces = await sb.mySpaces();
    return await backup.serverSnapshot(db, { spaces, shown, remote: sb.supabaseRemote, account: sb.accountRemote }, opts);
  } catch (e) {
    if (e instanceof DOMException && e.name === 'AbortError') throw e;
    console.warn('backup from the server failed; using this phone', e);
    return backup.phoneSnapshot(db, shown);
  }
}

export { getSyncStatus };
