import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { ACCOUNT_KINDS, RECORD_KINDS, type AccountKind, type RecordKind } from '../db/db';
import type { HowTo } from '../domain/howto';
import type { BaseRecord, ID } from '../domain/types';
import type { Remote, RemoteRow } from './replicator';
import { asAccountType, toSpace, type Departure, type SpaceRow, type SpaceServer } from './spaceServer';
import type { AccountType, SpaceInfo } from './status';
import type { TrainerServer } from './trainerView';

let client: SupabaseClient | null | undefined;

/** Where the session is kept: supabase-js's own default key, named so it can be read here too. */
const sessionKey = (url: string) => `sb-${new URL(url).hostname.split('.')[0]}-auth-token`;

interface SessionStorage {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

/**
 * The storage the session lives in, chosen as supabase-js chooses it: localStorage if a write
 * to it works now, else memory (localStorage full, or refused). Handed to the client and read by
 * `storedUserId`, so both look in the same place.
 */
function sessionStorage(): SessionStorage {
  try {
    const probe = `lswt-${Math.random()}${Math.random()}`;
    globalThis.localStorage.setItem(probe, probe);
    globalThis.localStorage.removeItem(probe);
    return globalThis.localStorage;
  } catch {
    const memory = new Map<string, string>();
    return {
      getItem: (key) => memory.get(key) ?? null,
      setItem: (key, value) => void memory.set(key, value),
      removeItem: (key) => void memory.delete(key),
    };
  }
}

let storage: SessionStorage | undefined;
const store = () => (storage ??= sessionStorage());

/**
 * How long a request may take, answer and all. A sync, a restore or a membership change holds the
 * lock every tab waits for (acrossTabs.ts), so a request that's never answered would stop them all.
 * Long enough for a full page or push on a poor connection.
 */
const ANSWER_LIMIT_MS = 30_000;
const TOO_LONG = 'the network took too long to answer';

/**
 * fetch, given up on after ANSWER_LIMIT_MS; an answer that comes later is never seen. The server
 * may still have done what was asked, so what's sent this way must be safe to send again. A
 * request with a signal of its own has no limit but that. An AbortError because supabase-js tries
 * a read that fails in any other way three more times.
 */
const limitedFetch: typeof fetch = (input, init) => {
  if (init?.signal) return fetch(input, init);
  const limit = new AbortController();
  setTimeout(() => limit.abort(new DOMException(TOO_LONG, 'AbortError')), ANSWER_LIMIT_MS);
  return fetch(input, { ...init, signal: limit.signal });
};

export function supabase(): SupabaseClient | null {
  if (client === undefined) {
    const url = import.meta.env.VITE_SUPABASE_URL?.trim();
    const key = import.meta.env.VITE_SUPABASE_ANON_KEY?.trim();
    client = url && key ? createClient(url, key, { global: { fetch: limitedFetch }, auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, flowType: 'pkce', storageKey: sessionKey(url), storage: store() } }) : null;
  }
  return client;
}

function must(): SupabaseClient {
  const c = supabase();
  if (!c) throw new Error('sync is not set up in this build');
  return c;
}

class SyncError extends Error {}

/** The CAPTCHA answer was refused or already used. The form keeps what was typed and gets a new answer. */
export const CHECK_REFUSED = "the check didn't go through. try again.";

/** The owner blocked this account, so nobody can sign in to it. */
export const ACCOUNT_BLOCKED = "this account is blocked. write to support@integratedsoftware.dev if you think that's a mistake.";

function fail(e: { message: string; code?: string } | null): asserts e is null {
  if (e?.code === 'captcha_failed') throw new SyncError(CHECK_REFUSED);
  if (e?.code === 'user_banned') throw new SyncError(ACCOUNT_BLOCKED);
  if (e) throw new SyncError(e.message.replace(/^AbortError: /, ''));
}

// ---------- auth: a typed code, not a link ----------
// A home-screen app on iPhone has its own storage, separate from Safari. A magic link opens in
// Safari and would sign in there, so she types the 6-digit code from the email instead.

// With CAPTCHA turned on in Supabase, sending a code needs a fresh Turnstile token (see Welcome).
export async function sendCode(email: string, captchaToken?: string): Promise<void> {
  const { error } = await must().auth.signInWithOtp({ email, options: { shouldCreateUser: true, captchaToken } });
  fail(error);
}

export async function verifyCode(email: string, token: string, captchaToken?: string): Promise<void> {
  const { error } = await must().auth.verifyOtp({ email, token, type: 'email', options: { captchaToken } });
  fail(error);
}

/**
 * Google: leaves for Google's sign-in and comes back to this page with a one-time code (PKCE),
 * which the client swaps for a session on load. Needs the Google provider on in Supabase.
 */
export async function signInWithGoogle(): Promise<void> {
  const { error } = await must().auth.signInWithOAuth({ provider: 'google', options: { redirectTo: `${location.origin}/` } });
  fail(error);
}

/**
 * Apple: the same redirect as Google's. Supabase always asks Apple for the address, which the person may hide,
 * and a name. Apple sends the name only the first time, and Supabase keeps it in the user's metadata.
 * The app never reads it.
 */
export async function signInWithApple(): Promise<void> {
  const { error } = await must().auth.signInWithOAuth({ provider: 'apple', options: { redirectTo: `${location.origin}/` } });
  fail(error);
}

/** Google's button: Supabase checks the ID token (audience = our client ID, nonce = SHA-256 of `rawNonce`). */
export async function signInWithGoogleToken(idToken: string, rawNonce: string): Promise<void> {
  const { error } = await must().auth.signInWithIdToken({ provider: 'google', token: idToken, nonce: rawNonce });
  fail(error);
}

/** Forgets this device's session without contacting the server (after the account is deleted). */
export async function forgetSession(): Promise<void> {
  const { error } = await must().auth.signOut({ scope: 'local' });
  fail(error);
}

export async function signOut(): Promise<void> {
  const { error } = await must().auth.signOut();
  fail(error);
}

export interface User {
  id: ID;
  email?: string;
  /** Whether Apple is one of this account's ways in, or the only one. */
  apple?: 'linked' | 'only';
}

function toUser(u: { id: ID; email?: string; app_metadata?: { providers?: unknown } }): User {
  const providers = Array.isArray(u.app_metadata?.providers) ? (u.app_metadata.providers as unknown[]) : [];
  return { id: u.id, email: u.email, ...(providers.includes('apple') ? { apple: providers.every((p) => p === 'apple') ? 'only' : 'linked' } : {}) };
}

/** Who is signed in. An expired session is renewed first: that needs the server, and takes many seconds to fail without it. */
export async function currentUser(): Promise<User | null> {
  const { data, error } = await must().auth.getSession();
  fail(error);
  const u = data.session?.user;
  return u ? toUser(u) : null;
}

/** Who the stored session is for, expired or not, without asking the server. An unreadable one is nobody's, as to supabase-js. */
export function storedUser(): User | null {
  const url = import.meta.env.VITE_SUPABASE_URL?.trim();
  if (!url) throw new SyncError('sync is not set up in this build');
  const raw = store().getItem(sessionKey(url));
  try {
    const u = raw ? (JSON.parse(raw) as { user?: Partial<Parameters<typeof toUser>[0]> } | null)?.user : undefined;
    return u?.id ? toUser({ ...u, id: u.id }) : null;
  } catch {
    return null;
  }
}

export const storedUserId = (): ID | undefined => storedUser()?.id;

/**
 * Hears of sign-ins and sign-outs, this tab's and others', with who is signed in now. On start,
 * supabase-js says nobody is when it couldn't renew an expired session, though it's still stored.
 */
export function onAuthChange(fn: (user: ID | undefined) => void): () => void {
  const { data } = must().auth.onAuthStateChange((event, session) => fn(session?.user.id ?? (event === 'INITIAL_SESSION' ? storedUserId() : undefined)));
  return () => data.subscription.unsubscribe();
}

// ---------- account type ----------

export async function myAccountType(): Promise<AccountType | null> {
  const { data, error } = await must().rpc('my_account_type');
  fail(error);
  return asAccountType(data);
}

/** Chosen once; returns what's stored (the first choice wins). */
export async function setAccountType(type: AccountType): Promise<AccountType | null> {
  const { data, error } = await must().rpc('set_account_type', { p_type: type });
  fail(error);
  return asAccountType(data);
}

// ---------- spaces ----------

export async function createSpace(name: string, personal = false): Promise<SpaceInfo> {
  let call = must().rpc('create_space', { p_name: name, p_personal: personal });
  // No limit on adding a client (a signal that never fires): it's made without the lock, and one
  // given up on may have been added, so trying again would add a second.
  if (!personal) call = call.abortSignal(new AbortController().signal);
  const { data, error } = await call.single<SpaceRow>();
  fail(error);
  return toSpace(data);
}

/** A wrong code comes back empty (the server counts it; 10 an hour, then it refuses). */
export async function joinSpace(code: string): Promise<SpaceInfo> {
  const { data, error } = await must().rpc('join_space', { p_code: code });
  fail(error);
  const row = ((data ?? []) as SpaceRow[])[0];
  if (!row) throw new SyncError('no trainer with that code');
  return toSpace(row);
}

async function spaceCall(fn: 'new_invite_code' | 'remove_client', space: ID): Promise<SpaceInfo> {
  const { data, error } = await must().rpc(fn, { p_space: space });
  fail(error);
  const row = ((data ?? []) as SpaceRow[])[0];
  if (!row) throw new SyncError('that space is gone');
  return toSpace(row);
}

/** Trainer: replaces the invite code (the old one stops working). */
export const newInviteCode = (space: ID) => spaceCall('new_invite_code', space);
/** Trainer: removes the client; the program stays, with a new invite code. */
export const removeClient = (space: ID) => spaceCall('remove_client', space);

async function voidCall(fn: 'leave_space' | 'delete_space' | 'delete_account', args: Record<string, unknown> = {}): Promise<void> {
  const { error } = await must().rpc(fn, args);
  fail(error);
}

/** Leaves a trainer or deletes a client space; false if the server refused. */
export async function departSpace(d: Departure): Promise<boolean> {
  const { data, error } = await must().rpc('depart_space', { p_operation: d.operation, p_action: d.action, p_space: d.space, p_membership: d.membership });
  fail(error);
  const row = ((data ?? []) as { operation: string; accepted: boolean }[])[0];
  if (row?.operation !== d.operation) throw new SyncError('unexpected answer from the server');
  return row.accepted;
}

/** Client: leaves the trainer. */
export const leaveSpace = (space: ID) => voidCall('leave_space', { p_space: space });
/** Trainer: deletes a client space and everything in it. */
export const deleteSpace = (space: ID) => voidCall('delete_space', { p_space: space });
/** Deletes this account and its data (see delete_account in schema.sql). */
export const deleteAccount = () => voidCall('delete_account');

/** Spaces this account belongs to, with its role in each. */
export async function mySpaces(): Promise<SpaceInfo[]> {
  const { data, error } = await must().rpc('my_spaces');
  fail(error);
  return ((data ?? []) as SpaceRow[]).map(toSpace);
}

/** The space lifecycle's seam (spaceServer.ts), on Supabase. */
export const supabaseSpaces: SpaceServer = { mySpaces, createSpace, joinSpace, newInviteCode, removeClient, departSpace, leaveSpace, deleteSpace, myAccountType, setAccountType };

// ---------- records ----------

interface RecordRow {
  kind: string;
  id: string;
  data: BaseRecord;
  updated_at: number | string;
  rev: number | string | null;
  /** Only from a push: why the server refused this row. */
  refused?: string | null;
}

function toRemote(r: RecordRow): RemoteRow<RecordKind> | null {
  if (!(RECORD_KINDS as readonly string[]).includes(r.kind)) return null;
  return { kind: r.kind as RecordKind, id: r.id, data: r.data, updated_at: Number(r.updated_at), rev: Number(r.rev), ...(r.refused ? { refused: r.refused } : {}) };
}

/** One space's records. */
export const supabaseRemote = (space: ID): Remote<RecordKind> => ({
  async push(rows) {
    const { data, error } = await must().rpc('push_records', { p_space: space, p_rows: rows });
    fail(error);
    return ((data ?? []) as RecordRow[]).map(toRemote).filter((r): r is RemoteRow<RecordKind> => r !== null);
  },
  async pull(after, limit, kinds) {
    const { data, error } = await must()
      .from('records')
      .select('kind, id, data, updated_at, rev')
      .eq('space_id', space)
      .in('kind', kinds)
      .gt('rev', after)
      .order('rev')
      .limit(limit)
      .returns<RecordRow[]>();
    fail(error);
    return data.map(toRemote).filter((r): r is RemoteRow<RecordKind> => r !== null);
  },
});

// ---------- the account's own records ----------

type AccountRecordRow = RecordRow;

function toAccountRow(r: AccountRecordRow): RemoteRow<AccountKind> | null {
  if (!(ACCOUNT_KINDS as readonly string[]).includes(r.kind)) return null;
  return { kind: r.kind as AccountKind, id: r.id, data: r.data, updated_at: Number(r.updated_at), rev: Number(r.rev), ...(r.refused ? { refused: r.refused } : {}) };
}

/** The signed-in account's own records. */
export const accountRemote: Remote<AccountKind> = {
  async push(rows) {
    const { data, error } = await must().rpc('push_account_records', { p_rows: rows });
    fail(error);
    return ((data ?? []) as AccountRecordRow[]).map(toAccountRow).filter((r): r is RemoteRow<AccountKind> => r !== null);
  },
  async pull(after, limit, kinds) {
    // Row-level security returns only this account's rows.
    const { data, error } = await must()
      .from('account_records')
      .select('kind, id, data, updated_at, rev')
      .in('kind', kinds)
      .gt('rev', after)
      .order('rev')
      .limit(limit)
      .returns<AccountRecordRow[]>();
    fail(error);
    return data.map(toAccountRow).filter((r): r is RemoteRow<AccountKind> => r !== null);
  },
};

/** Client spaces this account shares its body weight with. */
export async function myBodyShares(): Promise<ID[]> {
  const { data, error } = await must().rpc('my_body_shares');
  fail(error);
  // A set of ids (one id on its own from some servers).
  const list: unknown[] = Array.isArray(data) ? data : data ? [data] : [];
  return list.map((x) => (typeof x === 'object' && x !== null ? Object.values(x)[0] : x)).filter((x): x is ID => typeof x === 'string');
}

/** A client turns sharing body weight with this space's trainer on or off. */
export async function setBodyShare(space: ID, on: boolean): Promise<void> {
  const { error } = await must().rpc('set_body_share', { p_space: space, p_on: on });
  fail(error);
}

/** For a trainer: the client's body weight entries in this space, if shared (else none). */
export async function sharedBodyEntries(space: ID): Promise<{ id: string; data: unknown }[]> {
  const { data, error } = await must().rpc('shared_body_entries', { p_space: space });
  fail(error);
  return (data ?? []) as { id: string; data: unknown }[];
}

/** Client spaces this account shares its weekly check-ins with. */
export async function myCheckInShares(): Promise<ID[]> {
  const { data, error } = await must().rpc('my_check_in_shares');
  fail(error);
  const list: unknown[] = Array.isArray(data) ? data : data ? [data] : [];
  return list.map((x) => (typeof x === 'object' && x !== null ? Object.values(x)[0] : x)).filter((x): x is ID => typeof x === 'string');
}

/** A client turns sharing check-ins with this space's trainer on or off. */
export async function setCheckInShare(space: ID, on: boolean): Promise<void> {
  const { error } = await must().rpc('set_check_in_share', { p_space: space, p_on: on });
  fail(error);
}

/**
 * For a trainer: every client who shares check-ins, with those for weeks from `since` (YYYY-MM-DD).
 * A client who shares but has none comes back once with no id (unchecked: see isValidAccountRecord).
 */
export async function sharedCheckIns(since: string): Promise<{ space_id: ID; id: string | null; data: unknown }[]> {
  const { data, error } = await must().rpc('shared_check_ins', { p_since: since });
  fail(error);
  return (data ?? []) as { space_id: ID; id: string | null; data: unknown }[];
}

/**
 * The most rows one answer holds: Supabase's default "max rows", which cuts a longer one short
 * without saying so. A project mustn't set it lower.
 */
const SPACE_PAGE = 1000;

/** Records of these kinds in a space (for a trainer looking at a client's space without loading it). */
export async function spaceRecords(space: ID, kinds: RecordKind[], since?: number): Promise<RemoteRow<RecordKind>[]> {
  // By id: a row changed between two pages gets a newer rev and comes again.
  const rows = new Map<string, RecordRow>();
  for (let after = 0; ; ) {
    let q = must().from('records').select('kind, id, data, updated_at, rev').eq('space_id', space).in('kind', kinds).gt('rev', after);
    // Only rows changed after `since` (e.g. recent logs: a set is written when it's logged).
    if (since !== undefined) q = q.gt('updated_at', since);
    const { data, error } = await q.order('rev').limit(SPACE_PAGE).returns<RecordRow[]>();
    fail(error);
    for (const r of data) rows.set(`${r.kind}:${r.id}`, r);
    // Anything short of a full page was the last of them.
    if (data.length < SPACE_PAGE) break;
    after = Number(data.at(-1)!.rev);
  }
  return [...rows.values()].map(toRemote).filter((r): r is RemoteRow<RecordKind> => r !== null);
}

/** The trainer view's seam (trainerView.ts), as the signed-in account. */
export const supabaseTrainer: TrainerServer = { spaceRecords, sharedBodyEntries, sharedCheckIns };

// ---------- shared exercise library ----------

/** A failed library call, with Postgres's error code (22023 = bad input, 54000 = over a limit). */
export class LibraryError extends Error {
  constructor(
    message: string,
    readonly code: string | undefined,
  ) {
    super(message);
  }
}

async function libraryCall<T>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await must().rpc(fn, args);
  if (error) throw new LibraryError(error.message, error.code);
  return data as T;
}

/** Approved entries and this account's pending ones (unchecked: see parseSharedEntry). */
export const libraryList = () => libraryCall<unknown[]>('library_list');
export const librarySubmit = (c: { name: string; metric: string; muscles: string[]; mains?: number; equipment: string[]; howto?: HowTo }) =>
  libraryCall<unknown[]>('library_submit', {
    p_name: c.name,
    p_metric: c.metric,
    p_muscles: c.muscles,
    p_equipment: c.equipment,
    p_mains: c.mains ?? 1,
    p_howto: c.howto ?? null,
  });
export const libraryIsAdmin = () => libraryCall<boolean>('library_is_admin');
export const libraryPending = () => libraryCall<unknown[]>('library_pending');
export const libraryReview = (
  id: string,
  approve: boolean,
  fix: { name?: string; metric?: string; muscles?: string[]; mains?: number; equipment?: string[]; howto?: HowTo | null; dropHowTo?: boolean } = {},
) =>
  libraryCall<null>('library_review', {
    p_id: id,
    p_approve: approve,
    p_name: fix.name ?? null,
    p_metric: fix.metric ?? null,
    p_muscles: fix.muscles ?? null,
    p_equipment: fix.equipment ?? null,
    p_mains: fix.muscles ? (fix.mains ?? 1) : null,
    p_howto: fix.dropHowTo ? null : (fix.howto ?? null),
    p_drop_howto: fix.dropHowTo ?? false,
  });

export { SyncError };
