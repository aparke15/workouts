import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { ACCOUNT_KINDS, RECORD_KINDS, type AccountKind, type RecordKind } from '../db/db';
import type { BaseRecord, ID } from '../domain/types';
import type { Remote, RemoteRow } from './replicator';
import type { AccountType, SpaceInfo, SpaceRole } from './status';

let client: SupabaseClient | null | undefined;

export function supabase(): SupabaseClient | null {
  if (client === undefined) {
    const url = import.meta.env.VITE_SUPABASE_URL?.trim();
    const key = import.meta.env.VITE_SUPABASE_ANON_KEY?.trim();
    client = url && key ? createClient(url, key, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, flowType: 'pkce' } }) : null;
  }
  return client;
}

function must(): SupabaseClient {
  const c = supabase();
  if (!c) throw new Error('sync is not set up in this build');
  return c;
}

class SyncError extends Error {}

function fail(e: { message: string } | null): asserts e is null {
  if (e) throw new SyncError(e.message);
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

/** Reads the stored session (works offline). */
export async function currentUser(): Promise<{ id: ID; email?: string } | null> {
  const { data, error } = await must().auth.getSession();
  fail(error);
  const u = data.session?.user;
  return u ? { id: u.id, email: u.email } : null;
}

export function onAuthChange(fn: () => void): () => void {
  const { data } = must().auth.onAuthStateChange(() => fn());
  return () => data.subscription.unsubscribe();
}

// ---------- account type ----------

const asType = (v: unknown): AccountType | null => (v === 'trainer' || v === 'individual' ? v : null);

export async function myAccountType(): Promise<AccountType | null> {
  const { data, error } = await must().rpc('my_account_type');
  fail(error);
  return asType(data);
}

/** Chosen once; returns what's stored (the first choice wins). */
export async function setAccountType(type: AccountType): Promise<AccountType | null> {
  const { data, error } = await must().rpc('set_account_type', { p_type: type });
  fail(error);
  return asType(data);
}

// ---------- spaces ----------

interface SpaceRow {
  id: string;
  name: string;
  invite_code: string | null;
  invite_expires_at: string | null;
  personal: boolean;
  trainer_email: string | null;
  role: SpaceRole;
  members: number;
}

const toSpace = (r: SpaceRow): SpaceInfo => ({
  id: r.id,
  name: r.name,
  inviteCode: r.invite_code ?? undefined,
  inviteExpiresAt: r.invite_expires_at ? Date.parse(r.invite_expires_at) : undefined,
  role: r.role,
  personal: r.personal,
  trainerEmail: r.trainer_email ?? undefined,
  members: Number(r.members),
});

export async function createSpace(name: string, personal = false): Promise<SpaceInfo> {
  const { data, error } = await must().rpc('create_space', { p_name: name, p_personal: personal }).single<SpaceRow>();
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
  async pull(after, limit) {
    const { data, error } = await must()
      .from('records')
      .select('kind, id, data, updated_at, rev')
      .eq('space_id', space)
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
  async pull(after, limit) {
    // Row-level security returns only this account's rows.
    const { data, error } = await must()
      .from('account_records')
      .select('kind, id, data, updated_at, rev')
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

/** Records of these kinds in a space (for a trainer looking at a client's space without loading it). */
export async function spaceRecords(space: ID, kinds: RecordKind[], since?: number): Promise<RemoteRow<RecordKind>[]> {
  let q = must().from('records').select('kind, id, data, updated_at, rev').eq('space_id', space).in('kind', kinds);
  // Only rows changed after `since` (e.g. recent logs: a set is written when it's logged).
  if (since !== undefined) q = q.gt('updated_at', since);
  const { data, error } = await q.limit(5000).returns<RecordRow[]>();
  fail(error);
  return data.map(toRemote).filter((r): r is RemoteRow<RecordKind> => r !== null);
}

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
export const librarySubmit = (c: { name: string; metric: string; muscles: string[]; equipment: string[] }) =>
  libraryCall<unknown[]>('library_submit', { p_name: c.name, p_metric: c.metric, p_muscles: c.muscles, p_equipment: c.equipment });
export const libraryIsAdmin = () => libraryCall<boolean>('library_is_admin');
export const libraryPending = () => libraryCall<unknown[]>('library_pending');
export const libraryReview = (id: string, approve: boolean, fix: { name?: string; metric?: string; muscles?: string[]; equipment?: string[] } = {}) =>
  libraryCall<null>('library_review', { p_id: id, p_approve: approve, p_name: fix.name ?? null, p_metric: fix.metric ?? null, p_muscles: fix.muscles ?? null, p_equipment: fix.equipment ?? null });

export { SyncError };
