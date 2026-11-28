import { liveQuery } from 'dexie';
import { ACTIVE_PROGRAM, db, getSetting, setSetting } from '../db/db';
import { regenerate } from '../db/repo';
import { syncConfigured } from './config';
import { clearLocalRecords, markAllDirty, pendingCount, syncOnce } from './engine';
import * as sb from './supabase';
import { getSyncStatus, setSyncStatus, type SpaceInfo } from './status';

/*
 * When sync runs: on start, when the app comes back to the foreground or back online, every
 * 5 minutes while open, and 2 seconds after a local edit. One run at a time; a request during
 * a run queues exactly one more.
 */

const SPACE_KEY = 'sync.space';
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
    return typeof s.id === 'string' && typeof s.name === 'string' && typeof s.inviteCode === 'string' ? { id: s.id, name: s.name, inviteCode: s.inviteCode } : undefined;
  } catch {
    return undefined;
  }
}

/** After a pull the active program may be gone (or this device may have none yet). */
async function ensureActiveProgram(): Promise<void> {
  const id = await getSetting(ACTIVE_PROGRAM);
  const cur = id ? await db.programs.get(id) : undefined;
  if (cur && cur.deletedAt === undefined) return;
  const pick = (await db.programs.toArray())
    .filter((p) => p.deletedAt === undefined && !p.isTemplate && p.endedAt === undefined)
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
    setSyncStatus({ phase: 'signed-out', message: 'not signed in', email: undefined });
    return;
  }
  const space = await storedSpace();
  setSyncStatus({ email: user.email, space });
  if (!space) {
    setSyncStatus({ phase: 'no-space', message: 'signed in, not sharing yet' });
    return;
  }
  if (offline()) {
    setSyncStatus({ phase: 'offline', message: "offline. changes are saved here and will sync when you're back online." });
    return;
  }
  setSyncStatus({ phase: 'syncing', message: 'syncing' });
  try {
    for (let round = 0; round < MAX_ROUNDS; round++) {
      const r = await syncOnce(db, sb.supabaseRemote, space.id);
      // Remote edits to structure or logs move goals; regenerating is deterministic, so every
      // device lands on the same plans.
      for (const p of r.changedPrograms) await regenerate(p);
      if (r.pulled) await ensureActiveProgram();
      if ((await pendingCount(db)) === 0) break;
    }
    setSyncStatus({ phase: 'idle', message: 'up to date', lastSyncedAt: Date.now() });
  } catch (e) {
    console.error('sync failed', e);
    setSyncStatus({ phase: offline() ? 'offline' : 'error', message: describe(e) });
  }
}

/** Runs a sync now, or queues one after the run in progress. */
export function syncNow(): Promise<void> {
  if (inFlight) {
    again = true;
    return inFlight;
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

// ---------- account and space actions (used by the sync screen) ----------

export const sendCode = (email: string) => sb.sendCode(email.trim());

export async function verifyCode(email: string, code: string): Promise<void> {
  await sb.verifyCode(email.trim(), code.replace(/\s+/g, ''));
  await syncNow();
}

/** Signs out. Data stays on this device; it just stops syncing. */
export async function signOut(): Promise<void> {
  await sb.signOut();
  await db.settings.delete(SPACE_KEY);
  setSyncStatus({ space: undefined });
  await syncNow();
}

export const mySpaces = () => sb.mySpaces();

/**
 * 'share': this device's programs join the space (alongside what's there).
 * 'replace': this device's programs are dropped and it takes the space's.
 */
export type JoinMode = 'share' | 'replace';

async function connect(space: SpaceInfo, mode: JoinMode): Promise<void> {
  const prev = await storedSpace();
  if (mode === 'replace') {
    await clearLocalRecords(db, space.id);
    await db.settings.delete(ACTIVE_PROGRAM);
  } else if (prev?.id !== space.id) {
    await markAllDirty(db);
  }
  await setSetting(SPACE_KEY, JSON.stringify(space));
  setSyncStatus({ space });
  await syncNow();
  if (mode === 'replace') await ensureActiveProgram();
}

export async function createSpace(name: string): Promise<void> {
  await connect(await sb.createSpace(name.trim()), 'share');
}

export async function joinSpace(code: string, mode: JoinMode): Promise<void> {
  await connect(await sb.joinSpace(code), mode);
}

export async function connectSpace(space: SpaceInfo, mode: JoinMode): Promise<void> {
  await connect(space, mode);
}

/** Whether joining should ask what to do with this device's programs. */
export async function hasLocalPrograms(): Promise<boolean> {
  return (await db.programs.filter((p) => p.deletedAt === undefined).count()) > 0;
}

export { getSyncStatus };
