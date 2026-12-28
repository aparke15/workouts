import { RESTORED_GOAL, ACCOUNT_KINDS, ACTIVE_PROGRAM, RECORD_KINDS, SHOWN_SPACE, SPACE_LOADING, SpaceChanged, SpaceLoadingError, getSetting, newId, savedSpace, spaceIdentity, setSetting, withoutSyncMark, type AccountKind, type LiftDB, type Loading, type RecordKind } from '../db/db';
import { BACKUP_PREFIX } from '../db/backup';
import { dropLegacySample } from '../db/legacy';
import { SESSION_KEY, saveSession, storedSession } from '../db/workout';
import type { BaseRecord, ID, Setting } from '../domain/types';
import { OUTBOX } from '../db/library';
import { ACCOUNT_CURSOR, accountRecordSet } from './account';
import { CLIENT_WRITABLE, markAllDirty, pendingCount, spaceRecordSet } from './engine';
import { PUSH_BATCH, REFUSED_PREFIX, readRefused, same, type Remote } from './replicator';
import { AccountChanged, spaceList, type SpaceList } from './spaceList';
import type { SpaceServer } from './spaceServer';
import { LAST_SYNCED, setSyncStatus, type AccountType, type SpaceInfo, type SpaceRole } from './status';

/*
 * The space lifecycle: which space this phone shows, and what happens to the phone's records and
 * settings when it enters a space, switches to another, leaves one, is removed from one (or it's
 * deleted), and when it forgets everything (sign-out, account deleted).
 *
 * It reaches the server through one seam (SpaceServer), and it owns which settings go with what.
 * It doesn't sync: the runner (runner.ts) syncs around these steps.
 */

/** Whose account records this phone holds (a user id). Unset before the first sign-in and after a sign-out. */
const ACCOUNT_OWNER = 'account.owner';

/** What an account hadn't synced when another one signed in here (Kept, as JSON), by user id. */
const KEPT = 'account.kept:';

/** Each setting on this phone, by what it goes with. A key is matched exactly or by a prefix ending in `:` or `.`. */
export const SETTINGS = {
  /**
   * The space the phone shows. They go whenever it stops showing that space (switch, leave,
   * removed, deleted), with its records. SPACE_LOADING: its first pull hasn't finished.
   */
  space: [SHOWN_SPACE, RESTORED_GOAL, 'sync.cursor:', `${REFUSED_PREFIX}:`, ACTIVE_PROGRAM, SPACE_LOADING],
  /** The signed-in account, whichever space shows. They go when the phone forgets everything. */
  account: ['account.type', ACCOUNT_OWNER, ACCOUNT_CURSOR, `${REFUSED_PREFIX}.account:`, 'library.', LAST_SYNCED],
  /**
   * This phone. The workout in progress (SESSION_KEY) is tagged with its space: it's kept
   * through a switch and goes when that space is left, removed or deleted. `seeded` marks a
   * phone set up before accounts (legacy.ts). `backup.` is when this phone last saved a backup
   * and how long the nudge is snoozed (db/backup.ts): about this phone's storage, so it stays
   * through a sign-out, and so does KEPT, which is another account's. The rest go when the phone
   * forgets everything.
   */
  phone: [SESSION_KEY, 'seeded', BACKUP_PREFIX, KEPT],
} as const;

export type SettingsScope = keyof typeof SETTINGS;

const UNSYNCED = "this phone has changes that haven't synced yet. try again when you're online.";

const matches = (key: string, pattern: string) => (/[:.]$/.test(pattern) ? key.startsWith(pattern) : key === pattern);

/** What a setting goes with, or undefined for one nobody has listed. */
export function settingScope(key: string): SettingsScope | undefined {
  return (Object.keys(SETTINGS) as SettingsScope[]).find((scope) => SETTINGS[scope].some((p) => matches(key, p)));
}

async function deleteSettings(d: LiftDB, scope: SettingsScope): Promise<void> {
  for (const p of SETTINGS[scope] as readonly string[]) {
    if (/[:.]$/.test(p)) await d.settings.where('key').startsWith(p).delete();
    else await d.settings.delete(p);
  }
}

// Called in the same writer as the destination change.
async function resetSpace(d: LiftDB, next?: ID) {
  for (const k of RECORD_KINDS) await d.recordTable(k).clear();
  await d.staged.clear();
  await deleteSettings(d, 'space');
  if (next) await d.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ space: next } satisfies Loading) });
}

export async function clearSpace(d: LiftDB, next?: ID, check?: () => Promise<void>): Promise<void> {
  const done = next ? d.holdLoading(next) : () => d.readLoading();
  try {
    await d.syncWrite(async () => {
      await check?.();
      await resetSpace(d, next);
    });
  } finally {
    await done();
  }
}

/** Empties this phone's account records and the settings that go with the account. */
export async function clearAccount(d: LiftDB): Promise<void> {
  await d.syncWrite(async () => {
    for (const k of ACCOUNT_KINDS) await d.recordTable(k).clear();
    await deleteSettings(d, 'account');
  });
}

/** An account's own changes that the server doesn't have. */
interface Kept {
  /** Records not yet pushed, or refused. */
  rows: { kind: AccountKind; data: BaseRecord }[];
  /** Exercise suggestions not yet sent (db/library.ts). */
  outbox?: string;
  /** Records not yet pushed to a space, by its id. They stay here until they're sent (sendKept). */
  spaces?: Record<ID, SpaceRow[]>;
  /** The phone's own programs that weren't in a space yet, with their restored goals (db/restoredGoals.ts). */
  local?: { rows: SpaceRow[]; goals: Setting[] };
}

interface SpaceRow {
  kind: RecordKind;
  data: BaseRecord;
  /** Optional local context, never sent as part of a record. */
  source?: unknown;
}

export type CaptureGoalSource = (db: LiftDB, row: BaseRecord) => Promise<unknown>;

/** Whose account records are here. A phone from before ACCOUNT_OWNER tells by whose were last pulled. */
async function accountOwner(d: LiftDB, user: ID): Promise<ID | undefined> {
  const owner = await getSetting(ACCOUNT_OWNER, d);
  if (owner) return owner;
  const pulled = (await d.settings.where('key').startsWith(ACCOUNT_CURSOR).primaryKeys()).map((k) => k.slice(ACCOUNT_CURSOR.length));
  return pulled.includes(user) ? user : pulled[0];
}

/** Sets aside what `owner` hasn't synced, for when they sign in here again. Nothing else reads it. */
async function setAside(d: LiftDB, owner: ID, withoutSpace: boolean, capture?: CaptureGoalSource): Promise<void> {
  const refused = await readRefused(d, accountRecordSet(owner).refusedKey);
  const rows: Kept['rows'] = [];
  for (const kind of ACCOUNT_KINDS) {
    const ids = new Set(refused.filter((r) => r.kind === kind).map((r) => r.id));
    for (const row of await d.recordTable(kind).toArray()) if (row.dirty === 1 || ids.has(row.id)) rows.push({ kind, data: withoutSyncMark(row) });
  }
  const outbox = await getSetting(OUTBOX, d);
  const kept: Kept = { ...(await readKept(d, owner)), rows, outbox };

  if (withoutSpace) return writeKept(d, owner, kept);
  const shown = await savedSpace(d);
  // With no space shown, or while its programs are still joining their first one (Loading.local),
  // everything here is the phone's own.
  const own = !shown || (await d.loadingNow())?.local !== undefined;
  const records: SpaceRow[] = [];
  for (const kind of RECORD_KINDS) {
    const table = d.recordTable(kind);
    for (const row of await (own ? table.toArray() : table.where('dirty').equals(1).toArray())) records.push({ kind, data: withoutSyncMark(row) });
  }
  if (records.length && own) kept.local = { rows: records, goals: await d.settings.where('key').startsWith(RESTORED_GOAL).toArray() };
  else if (records.length && shown) {
    if (capture) for (const record of records) {
      if (record.kind === 'setPlans' && record.data.deletedAt == null) record.source = await capture(d, record.data);
    }
    // Some may still wait from an earlier time: the later version of a record counts.
    const byId = new Map([...(kept.spaces?.[shown.id] ?? []), ...records].map((r) => [`${r.kind}:${r.data.id}`, r]));
    kept.spaces = { ...kept.spaces, [shown.id]: [...byId.values()] };
  }
  await writeKept(d, owner, kept);
}

async function readKept(d: LiftDB, user: ID): Promise<Kept | undefined> {
  const raw = await getSetting(KEPT + user, d);
  return raw ? (JSON.parse(raw) as Kept) : undefined;
}

async function writeKept(d: LiftDB, user: ID, kept: Kept): Promise<void> {
  if (kept.rows.length || kept.outbox || kept.local || Object.keys(kept.spaces ?? {}).length) await setSetting(KEPT + user, JSON.stringify(kept), d);
  else await d.settings.delete(KEPT + user);
}

/** Puts back what was set aside for `user`, to go up with the next sync. What belongs to a space waits for sendKept. */
async function giveBack(d: LiftDB, user: ID): Promise<void> {
  const kept = await readKept(d, user);
  if (!kept) return;
  const { rows, outbox, spaces, local } = kept;
  for (const { kind, data } of [...rows, ...(local?.rows ?? [])]) {
    const here = await d.recordTable(kind).get(data.id);
    if (!here || here.updatedAt < data.updatedAt) await d.recordTable(kind).put({ ...data, dirty: 1 });
  }
  if (outbox) {
    const queued = JSON.parse((await getSetting(OUTBOX, d)) ?? '[]') as unknown[];
    await setSetting(OUTBOX, JSON.stringify([...(JSON.parse(outbox) as unknown[]), ...queued]), d);
  }
  await d.settings.bulkPut(local?.goals ?? []);
  await writeKept(d, user, { rows: [], spaces });
}

/**
 * Makes what this phone holds `user`'s, before any of it shows or syncs. A session can end
 * without a sign-out here (signed out on another device, say), which leaves the last account's
 * records and shown space behind: those go, and what it hadn't synced is set aside for it.
 * Records made before anyone signed in become `user`'s. Returns whether another account's went.
 */
export async function claimAccount(d: LiftDB, user: ID, capture?: CaptureGoalSource): Promise<boolean> {
  if ((await getSetting(ACCOUNT_OWNER, d)) === user) return false;
  try {
    return await d.syncWrite(async () => {
      const owner = await accountOwner(d, user);
      const another = owner !== undefined && owner !== user;
      if (another) {
        // Records of a space that can't be told stay as they are, and sync says so (see `change`).
        const unknown = (await getSetting(SHOWN_SPACE, d)) !== undefined && !(await savedSpace(d));
        await setAside(d, owner, unknown, capture);
        await clearAccount(d);
        if (!unknown) {
          await saveSession(undefined, d);
          await resetSpace(d);
        }
      }
      await giveBack(d, user);
      await setSetting(ACCOUNT_OWNER, user, d);
      return another;
    });
  } finally {
    await d.readLoading();
  }
}

/**
 * Sends what was set aside for `user` to the spaces it belongs to, whichever the phone shows: the
 * usual push, where the newer version of a record wins. What can't be sent now stays for the next
 * sync. What never can be goes: records of a space `user` is no longer in, or that they may not
 * write there, or that the server refuses.
 */
export async function sendKept(d: LiftDB, user: ID, spaces: readonly SpaceInfo[], remote: (space: ID) => Remote<RecordKind>,
  checkAccount: () => void, onFailure?: (space: ID, error: unknown) => boolean): Promise<void> {
  for (const [id, rows] of Object.entries((await readKept(d, user))?.spaces ?? {})) {
    const space = spaces.find((s) => s.id === id);
    if (space) {
      const { last } = spaceRecordSet(id);
      const mine = rows.filter((r) => space.role !== 'client' || CLIENT_WRITABLE.includes(r.kind));
      const later = (r: SpaceRow) => Number(last!(r.kind, r.data));
      mine.sort((a, b) => later(a) - later(b));
      try {
        for (let i = 0; i < mine.length; i += PUSH_BATCH) {
          checkAccount();
          const back = await remote(id).push(mine.slice(i, i + PUSH_BATCH).map(({ kind, data }) => ({ kind, id: data.id, data, updated_at: data.updatedAt })));
          for (const r of back) if (r.refused) console.warn('a record set aside was refused', r.kind, r.refused);
        }
      } catch (e) {
        if (e instanceof AccountChanged) throw e;
        // A comparison can contain personal records. Keep them queued for
        // the owner, and let the protocol handle it without logging the pair.
        if (onFailure?.(id, e)) continue;
        console.warn("records set aside couldn't be sent", e);
        continue;
      }
    }
    await d.syncWrite(async () => {
      const kept = await readKept(d, user);
      checkAccount();
      if (!kept?.spaces?.[id]) return;
      // Another tab can set more aside while a push is in flight, even a
      // correction to the same set. Retire only the versions we handled.
      const handled = new Set(rows.map(row => JSON.stringify(row)));
      const pending = kept.spaces[id].filter(row => !handled.has(JSON.stringify(row)));
      if (pending.length) kept.spaces[id] = pending;
      else delete kept.spaces[id];
      await writeKept(d, user, kept);
    });
  }
}

/** Reattach just the disputed row after its original space has loaded.
 * This and retiring the saved copy must commit together. Never replace a
 * newer edit, a refused row or a pending record from a different owner. */
export async function recoverKeptPlan(d: LiftDB, user: ID, id: ID, destination: string,
  local: BaseRecord, downloaded: BaseRecord, checkAccount: () => void, verify: (source: unknown) => Promise<void>) {
  await d.syncWrite(async () => {
    checkAccount();
    if (await getSetting(ACCOUNT_OWNER, d) !== user) throw new AccountChanged();
    const shown = await spaceIdentity(d);
    if (shown.id !== id || shown.token !== destination || await d.loadingNow()) throw new SpaceChanged();
    const kept = await readKept(d, user);
    const rows = kept?.spaces?.[id];
    const index = rows?.findIndex(row => row.kind === 'setPlans' && same(row.data, local)) ?? -1;
    const table = d.recordTable('setPlans');
    const current = await table.get(local.id);
    const refused = await readRefused(d, spaceRecordSet(id).refusedKey);
    if (!kept?.spaces || !rows || index < 0 || !current || current.dirty === 1 ||
        !same(withoutSyncMark(current), downloaded) || refused.some(r => r.kind === 'setPlans' && r.id === local.id)) {
      throw new Error('the saved goal changed. sync again to review it.');
    }
    await verify(rows[index]!.source);
    await table.put({ ...local, dirty: 1 });
    rows.splice(index, 1);
    if (!rows.length) delete kept.spaces[id];
    await writeKept(d, user, kept);
    checkAccount();
  });
}

export async function storedSpace(d: LiftDB): Promise<SpaceInfo | undefined> {
  const s = await savedSpace(d);
  if (!s) return undefined;
  // Saved before roles existed: it was ours, so we're its trainer. Refreshed from the server on the next sync.
  const role: SpaceRole = s.role === 'client' ? 'client' : 'trainer';
  return { id: s.id, name: s.name, inviteCode: s.inviteCode, inviteExpiresAt: s.inviteExpiresAt, role, personal: s.personal === true, trainerEmail: s.trainerEmail, members: s.members ?? 1 };
}

export interface SpaceTarget {
  id: ID;
  token: string;
}

export interface SpaceLifecycle {
  /** The space this phone shows (works offline). */
  shown(): Promise<SpaceInfo | undefined>;
  /** The shown space, if it's a client space and this account has `role` in it; else throws. */
  shownAs(role: SpaceRole): Promise<SpaceInfo>;
  /** Makes what this phone holds `user`'s, setting aside another account's (see claimAccount). */
  claim(user: ID, capture?: CaptureGoalSource): Promise<void>;
  /** The account type kept on this phone; undefined until it's known. */
  accountType(): Promise<AccountType | undefined>;
  /** Fetches the account type if it isn't known yet. It never changes once chosen, so it's then kept. */
  learnAccountType(): Promise<AccountType | null>;
  /** Picks this account's type, once, right after the first sign-in. */
  chooseAccountType(type: AccountType): Promise<AccountType | null>;
  /**
   * Asks the server which spaces this account is in, and settles what the phone shows: the shown
   * space refreshed, or dropped if the account was removed from it (or it was deleted); else one
   * entered (see `enter`). A workout in progress from a space the account is no longer in goes.
   */
  refresh(): Promise<{ space?: SpaceInfo; spaces: SpaceInfo[]; destination: string }>;
  /**
   * Whether `spaces` says something new about what this phone holds: the shown space is gone
   * from it or has changed, or the space of the workout in progress is gone.
   */
  differs(spaces: SpaceInfo[]): Promise<boolean>;
  /** The second half of `refresh`, for a list of spaces already in hand. Not under a sync run. */
  settle(spaces: SpaceInfo[], expected?: string): Promise<SpaceInfo | undefined>;
  /**
   * Shows another space. This phone's changes must already be up (else it throws): the shown
   * space's records and settings go, and the new one's are pulled by the next sync. It's loading
   * until then (SPACE_LOADING). The workout in progress stays, tagged with the space it belongs to.
   */
  switchTo(space: SpaceInfo): Promise<void>;
  /** The account's own space, made now if it has none (the server makes at most one). */
  personalSpace(spaces: SpaceInfo[]): Promise<SpaceInfo>;
  /** Trainer: a new client space (not shown yet). */
  createClientSpace(name: string): Promise<SpaceInfo>;
  /** Joins a trainer with the code they sent (not shown yet). */
  joinTrainer(code: string): Promise<SpaceInfo>;
  /**
   * Client: leaves the shown space. The phone then shows none until the next refresh. Its changes
   * must already be up (else it throws, still in the space), and nothing can be logged while the
   * server is asked. If that fails, the space stays loading (SPACE_LOADING): the server may have
   * let the client go all the same, so only the next sync can say whether logging is safe again.
   */
  leave(expected?: SpaceTarget): Promise<void>;
  /** Trainer: deletes the shown client space. The phone then shows none until the next refresh. */
  deleteShown(expected?: SpaceTarget): Promise<void>;
  /** Trainer: removes the client from the shown space. Its records stay on this phone. */
  removeClient(expected?: SpaceTarget): Promise<void>;
  /** Trainer: a new invite code for the shown space. */
  newInviteCode(expected?: SpaceTarget): Promise<void>;
  /**
   * Empties this phone: every record and every setting but its own backup times and KEPT. With
   * `deleted`, an account that no longer exists, that account's KEPT goes too.
   */
  forget(deleted?: ID): Promise<void>;
}

export function spaceLifecycle(d: LiftDB, server: SpaceServer, list: SpaceList = spaceList(async () => undefined)): SpaceLifecycle {
  // Whether `refresh` has had the account's spaces since signing in (see refresh).
  let looked = false;
  // Only call inside the writer that checked the previous destination.
  async function store(space: SpaceInfo): Promise<void> {
    const prior = await savedSpace(d);
    const generation = prior?.id === space.id ? prior.generation : newId();
    await setSetting(SHOWN_SPACE, JSON.stringify({ ...space, generation }), d);
    await tagWorkout(space.id);
  }

  async function change(expected: string, write: () => Promise<SpaceInfo | undefined>) {
    try {
      const result = await d.syncWrite(async () => {
        if ((await spaceIdentity(d)).token !== expected) throw new SpaceChanged();
        // A damaged destination is not evidence of first use. Only an empty
        // space can be repaired without guessing who owns the local records.
        if ((await getSetting(SHOWN_SPACE, d)) !== undefined && !(await savedSpace(d))) {
          const occupied = (await Promise.all(RECORD_KINDS.map(k => d.recordTable(k).count()))).some(Boolean);
          if (occupied || await d.staged.count() || await storedSession(d) || await d.loadingNow()) {
            throw new Error("sync paused: can't identify the space for these workouts. Your local records are unchanged.");
          }
        }
        const space = await write();
        if (space) await store(space);
        return { space, destination: (await spaceIdentity(d)).token };
      });
      setSyncStatus({ space: result.space });
      return result;
    } finally {
      await d.readLoading();
    }
  }

  async function updateShown(expected: SpaceTarget | undefined, role: SpaceRole, request: (id: ID) => Promise<SpaceInfo | void>, before?: (target: SpaceTarget) => Promise<void>) {
    // Validate in one read immediately before dispatch. Never retarget the request
    // to a different space if another tab has changed what this phone shows.
    const current = await spaceIdentity(d);
    if (!current.id || current.personal || current.role !== role) throw new SpaceChanged();
    const target = expected ?? { id: current.id, token: current.token };
    if (current.id !== target.id || current.token !== target.token) throw new SpaceChanged();
    await before?.(target);
    const updated = await request(target.id);
    await change(target.token, async () => {
      if (updated) {
        if (updated.id !== target.id) throw new SpaceChanged();
        return updated;
      }
      await goneFrom(target.id);
      return undefined;
    });
  }

  /**
   * Before a client leaves: checks nothing waits to go up, and marks the space loading in the same
   * transaction, so no tab can log to it from then on. Checking when the space is cleared would be
   * too late: the server has let the client go by then, and refuses whatever was logged meanwhile.
   * The mark is an ordinary first load's, so if the leave fails or the app closes halfway, the
   * next sync ends it (still in the space) or clears the space (no longer in it).
   */
  async function closeForLeaving(target: SpaceTarget): Promise<void> {
    await d.syncWrite(async () => {
      if ((await spaceIdentity(d)).token !== target.token) throw new SpaceChanged();
      const loading = await d.loadingNow();
      // Programs of the phone's own stay writable during a load (Loading.local), and it can't be
      // swapped for a plain mark without losing track of them.
      if (loading?.local) throw new SpaceLoadingError();
      if ((await pendingCount(d)) > 0) throw new Error(UNSYNCED);
      if (!loading) await d.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ space: target.id } satisfies Loading) });
    });
    await d.readLoading();
  }

  /** A workout in progress not tagged with a space (started with none shown) belongs to `space`. */
  async function tagWorkout(space: ID): Promise<void> {
    const s = await storedSession(d);
    if (s && s.spaceId === undefined) await saveSession({ ...s, spaceId: space }, d);
  }

  /** The workout in progress goes if it belongs to `space`. */
  async function dropWorkout(space: ID): Promise<void> {
    if ((await storedSession(d))?.spaceId === space) await saveSession(undefined, d);
  }

  /** The phone stops showing `space`, as if it had never had it: records, settings, its workout in progress. */
  async function goneFrom(space: ID): Promise<void> {
    await tagWorkout(space);
    await dropWorkout(space);
    await resetSpace(d);
  }

  /**
   * Keep the shown space if membership still permits it. When entering a space for the
   * first time, programs made here go to the account's
   * personal space, and stay usable while its first sync brings the rest (see syncSpace). With
   * nothing here, open the space the account already uses: a trainer's if it has one (it's being
   * trained), else its own. That comes down from nothing, so it's loading (SPACE_LOADING) from
   * now. With neither, there's nothing to load: the phone is usable as it is.
   */
  async function settle(spaces: SpaceInfo[], expected: string) {
    // Creating a personal space needs the network. Roll back the tentative
    // entry, then recheck the original identity and local rows on return.
    const needPersonal = new Error('personal space required');
    const attempt = (available: SpaceInfo[]) => change(expected, async () => {
      const workout = (await storedSession(d))?.spaceId;
      if (workout && !available.some((s) => s.id === workout)) await dropWorkout(workout);
      const shown = await storedSpace(d);
      if (shown) {
        const fresh = available.find((s) => s.id === shown.id);
        if (fresh) return fresh;
        await goneFrom(shown.id);
      }
      if (await d.loadingNow()) {
        await d.staged.clear();
        await d.settings.delete(SPACE_LOADING);
      }
      await dropLegacySample(d);
      if ((await d.programs.count()) > 0) {
        const personal = available.find((s) => s.personal);
        if (!personal) throw needPersonal;
        await markAllDirty(d);
        return personal;
      }
      const pick = available.find((s) => s.role === 'client') ?? available.find((s) => s.personal) ?? available[0];
      if (pick) await d.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ space: pick.id } satisfies Loading) });
      return pick;
    });
    try {
      return await attempt(spaces);
    } catch (error) {
      if (error !== needPersonal) throw error;
      return attempt([...spaces, await life.personalSpace(spaces)]);
    }
  }

  const life: SpaceLifecycle = {
    shown: () => storedSpace(d),

    async shownAs(role) {
      const s = await storedSpace(d);
      if (!s || s.personal || s.role !== role) throw new Error(role === 'client' ? "you're not training with anyone here" : "this isn't a client's space");
      return s;
    },

    async claim(user, capture) {
      if (await claimAccount(d, user, capture)) looked = false;
    },

    async accountType() {
      const t = await getSetting('account.type', d);
      return t === 'trainer' || t === 'individual' ? t : undefined;
    },

    async learnAccountType() {
      const known = await life.accountType();
      if (known) return known;
      const remote = await server.myAccountType();
      if (remote) await setSetting('account.type', remote, d);
      // Another tab may have completed setup before this older reply arrived.
      const t = remote ?? await life.accountType() ?? null;
      setSyncStatus({ accountType: t });
      return t;
    },

    async chooseAccountType(type) {
      const stored = await server.setAccountType(type);
      if (stored) await setSetting('account.type', stored, d);
      setSyncStatus({ accountType: stored });
      return stored;
    },

    async refresh() {
      // The first time, with nothing on the phone and no space shown, screens say it's loading
      // until it's settled which space to show: the list of spaces is known (and shown) a moment
      // before that. Not again: an account with no space stays as it is (a program half made, say).
      const before = await spaceIdentity(d);
      const entering = !looked && !d.loading && !(await storedSpace(d)) && (await d.programs.count()) === 0;
      // Held until the space is entered, however long the list takes and whatever screen opens meanwhile.
      const entered = entering ? d.holdLoading('') : undefined;
      try {
        const { spaces } = await list.ask(() => server.mySpaces());
        looked = true;
        return { ...(await settle(spaces, before.token)), spaces };
      } finally {
        await entered?.();
      }
    },

    async differs(spaces) {
      const workout = (await storedSession(d))?.spaceId;
      if (workout && !spaces.some((s) => s.id === workout)) return true;
      const shown = await storedSpace(d);
      if (!shown) return false; // entering a first space is left to a sync
      const fresh = spaces.find((s) => s.id === shown.id);
      return !fresh || (Object.keys(shown) as (keyof SpaceInfo)[]).some((k) => fresh[k] !== shown[k]);
    },

    async settle(spaces, expected) {
      return (await settle(spaces, expected ?? (await spaceIdentity(d)).token)).space;
    },

    async switchTo(space) {
      const from = await spaceIdentity(d);
      if (from.id === space.id) return;
      const switched = d.holdLoading(space.id);
      try {
        await change(from.token, async () => {
          if (from.id) await tagWorkout(from.id);
          if ((await pendingCount(d)) > 0 || (!from.id && (await d.programs.count()) > 0)) {
            throw new Error(UNSYNCED);
          }
          await resetSpace(d, space.id);
          return space;
        });
      } finally {
        await switched();
      }
    },

    personalSpace: async (spaces) => spaces.find((s) => s.personal) ?? (await server.createSpace('my programs', true)),
    createClientSpace: (name) => server.createSpace(name.trim()),
    joinTrainer: (code) => server.joinSpace(code),

    leave: (expected) => updateShown(expected, 'client', (id) => server.leaveSpace(id), closeForLeaving),
    deleteShown: (expected) => updateShown(expected, 'trainer', (id) => server.deleteSpace(id)),
    removeClient: (expected) => updateShown(expected, 'trainer', (id) => server.removeClient(id)),
    newInviteCode: (expected) => updateShown(expected, 'trainer', (id) => server.newInviteCode(id)),

    async forget(deleted) {
      looked = false;
      await d.syncWrite(async () => {
        await resetSpace(d);
        await clearAccount(d);
        const keep = (await d.settings.toArray()).filter((s) => s.key.startsWith(BACKUP_PREFIX) || (s.key.startsWith(KEPT) && s.key !== KEPT + deleted));
        await d.settings.clear();
        await d.settings.bulkPut(keep);
      });
      await d.readLoading();
      setSyncStatus({ space: undefined, spaces: undefined, accountType: undefined, bodyShares: undefined });
    },
  };
  return life;
}
