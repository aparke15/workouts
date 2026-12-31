import 'fake-indexeddb/auto';
import { baseline, GoalConflict } from '../db/restoredGoals';
import * as engine from './engine';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { logSet } from '../db/repo';
import Dexie from 'dexie';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { queueContribution, readOutbox, readShared } from '../db/library';
import { RECORD_KINDS, SHOWN_SPACE, SPACE_LOADING, SpaceChanged, db, setSetting, spaceIdentity, withoutSyncMark, type Staged } from '../db/db';
import type { BodyEntry, Program, SetLog } from '../domain/types';
import { cursorKey, pendingCount } from './engine';
import { accountGuard, addClient, confirmGoals, clientOverview, deleteAccount, deleteClientSpace, joinTrainer, leaveTrainer, makeBackup, newInviteCode, openMyPrograms, refreshLibrary, removeClient, setBodyShare, setCheckInShare, signOut, switchSpace, syncNow } from './runner';
import { clearSpace, spaceLifecycle, storedSpace } from './spaceLifecycle';
import { getSyncStatus, setSyncStatus, type SpaceInfo } from './status';
import * as sb from './supabase';

/*
 * What the runner does around the clients overview: whose list of spaces it keeps, what it does
 * to the shown space on news of it, and what it does when it can't ask. The server is stood in
 * for, so its answers can be held back.
 */

vi.mock('./config', () => ({ syncConfigured: () => true }));
vi.mock('./engine', async (original) => {
  const engine = await original<typeof import('./engine')>();
  return { ...engine, pendingCount: vi.fn(engine.pendingCount) };
});
vi.mock('./supabase', () => ({
  currentUser: vi.fn(),
  signOut: vi.fn(async () => {}),
  deleteAccount: vi.fn(async () => {}),
  forgetSession: vi.fn(async () => {}),
  librarySubmit: vi.fn(async () => {}),
  LibraryError: class extends Error {
    constructor(message: string, readonly code?: string) {
      super(message);
    }
  },
  storedUserId: vi.fn(),
  storedUser: vi.fn(),
  mySpaces: vi.fn(),
  supabaseSpaces: {
    deleteSpace: vi.fn(async () => {}),
    leaveSpace: vi.fn(async () => {}),
    newInviteCode: vi.fn(),
    removeClient: vi.fn(),
    createSpace: vi.fn(),
    joinSpace: vi.fn(),
    mySpaces: vi.fn(async () => []),
    myAccountType: vi.fn(async () => 'trainer'),
  },
  accountRemote: { push: vi.fn(async () => []), pull: vi.fn(async () => []) },
  supabaseRemote: vi.fn(() => ({ push: async () => [], pull: async () => [] })),
  myBodyShares: vi.fn(async () => []),
  myCheckInShares: vi.fn(async () => []),
  setBodyShare: vi.fn(async () => {}),
  setCheckInShare: vi.fn(async () => {}),
  libraryList: vi.fn(async () => []),
  supabaseTrainer: { spaceRecords: vi.fn(async () => []), sharedCheckIns: vi.fn(async () => []), sharedBodyEntries: vi.fn(async () => []) },
}));

const client = (name: string): SpaceInfo => ({ id: name, name, role: 'trainer', personal: false, members: 2 });
const program: Program = { id: 'p', createdAt: 1, updatedAt: 1, name: 'block', weeks: 6, notes: '', isTemplate: false };
const names = () => (getSyncStatus().spaces ?? []).map((s) => s.name);
const signedIn = (id?: string) => {
  vi.mocked(sb.currentUser).mockResolvedValue(id ? { id } : null);
  vi.mocked(sb.storedUserId).mockReturnValue(id);
  vi.mocked(sb.storedUser).mockReturnValue(id ? { id } : null);
};

/** The next list of spaces, answered when the test says. */
function heldList() {
  let answer = (_: SpaceInfo[]) => {};
  vi.mocked(sb.mySpaces).mockReturnValueOnce(new Promise((r) => (answer = r)));
  const asked = () => vi.waitFor(() => expect(sb.mySpaces).toHaveBeenCalled());
  return { asked, answer: (spaces: SpaceInfo[]) => answer(spaces) };
}

beforeEach(async () => {
  // Before anything can sync: the last test's stand-ins would still answer.
  vi.unstubAllGlobals();
  signedIn('a');
  // A sync the last test set off is over before the phone is emptied.
  await syncNow();
  await db.delete();
  await db.open();
  vi.clearAllMocks();
  setSyncStatus({ spaces: undefined });
});

it('never assigns client records to a personal space when the saved destination is damaged', async () => {
  await db.syncWrite(async () => { await db.programs.put(program); });
  const original = await db.programs.get(program.id);
  await setSetting(SHOWN_SPACE, '{');
  const home = { ...client('home'), personal: true };
  vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([home, client('ann')]);
  await syncNow();
  await syncNow();
  expect(sb.supabaseRemote).not.toHaveBeenCalled();
  expect((await db.settings.get(SHOWN_SPACE))?.value).toBe('{');
  expect(await db.programs.get(program.id)).toEqual(original);
  expect(getSyncStatus().phase).toBe('error');
  vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]);
});

it('keeps onboarding completed in another tab while an older null response was pending', async () => {
  vi.mocked(sb.supabaseSpaces.myAccountType).mockImplementationOnce(async () => {
    await setSetting('account.type', 'trainer');
    return null;
  });
  await syncNow();
  expect(getSyncStatus().accountType).toBe('trainer');
});

it('syncs a space saved before roles existed on the first try, keeping the same destination', async () => {
  const home = { ...client('home'), personal: true };
  // An old marker: no role, personal or generation. The refresh fills them in.
  await setSetting(SHOWN_SPACE, JSON.stringify({ id: home.id, name: home.name }));
  const before = await spaceIdentity();
  vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([{ ...home, personal: false }]);
  await syncNow();
  expect(getSyncStatus().phase).toBe('idle');
  expect(sb.supabaseRemote).toHaveBeenCalledWith(home.id);
  expect((await spaceIdentity()).token).toBe(before.token);
  vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]);
});

it('repairs malformed space JSON during sync and retains the new generation on refresh', async () => {
  const home = { ...client('home'), personal: true };
  await setSetting(SHOWN_SPACE, '{');
  vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValueOnce([home]).mockResolvedValueOnce([home]);
  await syncNow();
  expect(getSyncStatus().phase).toBe('idle');
  expect(await storedSpace(db)).toMatchObject(home);
  const saved = (await db.settings.get(SHOWN_SPACE))!.value;
  expect(JSON.parse(saved).generation).toBeTruthy();
  await syncNow();
  expect(getSyncStatus().phase).toBe('idle');
  expect((await db.settings.get(SHOWN_SPACE))!.value).toBe(saved);
});

describe('an expired session', () => {
  const home = { ...client('home'), personal: true };
  beforeEach(async () => {
    await setSetting(SHOWN_SPACE, JSON.stringify(home));
    setSyncStatus({ phase: 'starting', space: undefined });
  });

  it("isn't renewed offline: what's on the phone shows at once, and can be backed up", async () => {
    vi.stubGlobal('navigator', { onLine: false });
    // What supabase-js does: retries for many seconds before it gives up.
    vi.mocked(sb.currentUser).mockReturnValue(new Promise(() => {}));
    await syncNow();
    expect(getSyncStatus()).toMatchObject({ phase: 'offline', accountId: 'a', space: home });
    expect((await makeBackup()).source).toBe('phone');
    expect(sb.currentUser).not.toHaveBeenCalled();
  });

  it("shows what's on the phone while it's being renewed, and still does if that fails", async () => {
    let fail = (_: Error) => {};
    vi.mocked(sb.currentUser).mockReturnValueOnce(new Promise((_, reject) => (fail = reject)));
    const sync = syncNow();
    await vi.waitFor(() => expect(getSyncStatus()).toMatchObject({ phase: 'syncing', space: home }));
    fail(new Error('Failed to fetch'));
    await sync;
    expect(getSyncStatus()).toMatchObject({ phase: 'error', message: "couldn't reach the server. it will try again.", accountId: 'a', space: home });
    expect(sb.supabaseSpaces.mySpaces).not.toHaveBeenCalled();
  });

  it('is signed out if the server refuses to renew it', async () => {
    vi.mocked(sb.currentUser).mockImplementationOnce(async () => {
      vi.mocked(sb.storedUser).mockReturnValue(null); // supabase-js forgets it
      throw new Error('Invalid Refresh Token');
    });
    await syncNow();
    expect(getSyncStatus().phase).toBe('signed-out');
  });
});

describe("another account signing in after a session that ended without a sign-out here", () => {
  const entry = (id: string, updatedAt = 1): BodyEntry => ({ id, date: '2026-12-01', weight: 180, unit: 'lb', createdAt: 1, updatedAt });
  const push = vi.mocked(sb.accountRemote.push);
  const sent = () => push.mock.calls.flatMap(([rows]) => rows.map((r) => r.id));
  const here = async () => (await db.bodyEntries.toArray()).map((e) => e.id).sort();
  const signIn = async (id: string) => {
    signedIn(id);
    await syncNow();
  };

  /** Account a has synced 'old', then weighed in as 'new' before its session ended. */
  async function endedWithUnsent() {
    await db.bodyEntries.add(entry('old'));
    await signIn('a');
    expect(sent()).toEqual(['old']);
    push.mockClear();
    signedIn(undefined);
    await syncNow();
    expect(getSyncStatus().phase).toBe('signed-out');
    await db.bodyEntries.add(entry('new'));
  }

  it("sends and shows it none of the last account's records, and takes its own account type", async () => {
    await endedWithUnsent();
    vi.mocked(sb.supabaseSpaces.myAccountType).mockResolvedValueOnce('individual');
    await signIn('b');
    expect(getSyncStatus().phase).toBe('no-space');
    expect(sent()).toEqual([]);
    expect(await here()).toEqual([]);
    expect(getSyncStatus()).toMatchObject({ accountType: 'individual', pending: 0 });
  });

  it("sends the last account's records once it signs in again, even after the other signed out", async () => {
    await endedWithUnsent();
    await signIn('b');
    await db.bodyEntries.add(entry('b'));
    await syncNow();
    expect(sent()).toEqual(['b']);
    vi.mocked(sb.signOut).mockImplementationOnce(async () => signedIn(undefined));
    await signOut();
    expect(await here()).toEqual([]);
    push.mockClear();
    await signIn('a');
    expect(sent()).toEqual(['new']);
    expect(await here()).toEqual(['new']);
    // Given back once: nothing is left set aside.
    expect((await db.settings.toCollection().primaryKeys()).filter((k) => k.startsWith('account.kept'))).toEqual([]);
  });

  it('keeps each account to its own as they take turns', async () => {
    await endedWithUnsent();
    await signIn('b');
    await db.bodyEntries.add(entry('b'));
    await signIn('a');
    expect(sent()).toEqual(['new']);
    push.mockClear();
    await signIn('b');
    expect(sent()).toEqual(['b']);
    expect(await here()).toEqual(['b']);
  });

  it('sets aside refused records and unsent exercise suggestions too', async () => {
    push.mockImplementationOnce(async (rows) => rows.map((r) => ({ ...r, rev: 0, refused: 'too large' })));
    await db.bodyEntries.add(entry('refused'));
    await signIn('a');
    vi.stubGlobal('navigator', { onLine: false });
    await queueContribution({ name: 'sled push', metric: 'time', muscles: ['quads'], equipment: [] });
    vi.unstubAllGlobals();
    push.mockClear();
    await signIn('b');
    expect(sent()).toEqual([]);
    expect(sb.librarySubmit).not.toHaveBeenCalled();
    expect(await readOutbox()).toEqual([]);
    expect(getSyncStatus().refused).toEqual([]);
    await signIn('a');
    expect(sent()).toEqual(['refused']);
    expect(sb.librarySubmit).toHaveBeenCalledWith(expect.objectContaining({ name: 'sled push' }));
  });

  it("sends the last account's unsent workouts to its own space when it's back, and never as the other", async () => {
    const home = { ...client('home'), personal: true };
    const pushed: [string, string[]][] = [];
    vi.mocked(sb.supabaseRemote).mockImplementation((space) => ({
      push: async (rows) => {
        pushed.push([`${space} as ${sb.storedUserId()}`, rows.map((r) => r.id)]);
        return [];
      },
      pull: async () => [],
    }));
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([home]);
    await signIn('a');
    await db.programs.put(program);
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]);
    await signIn('b');
    expect(getSyncStatus()).toMatchObject({ phase: 'no-space', space: undefined, pending: 0 });
    expect(pushed).toEqual([]);
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([home]);
    await signIn('a');
    expect(pushed).toEqual([['home as a', ['p']]]);
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]);
    vi.mocked(sb.supabaseRemote).mockImplementation(() => ({ push: async () => [], pull: async () => [] }));
  });

  it("knows whose records they are on a phone from before that was kept", async () => {
    await endedWithUnsent();
    await db.settings.delete('account.owner');
    await signIn('b');
    expect(sent()).toEqual([]);
    push.mockClear();
    await signIn('a');
    expect(sent()).toEqual(['new']);
  });

  it('gives records made before anyone signed in to the first account', async () => {
    await db.bodyEntries.add(entry('mine'));
    await signIn('b');
    expect(sent()).toEqual(['mine']);
    expect(await here()).toEqual(['mine']);
  });

  it("sends nothing once the account has changed partway through a sync", async () => {
    await signIn('a');
    await db.bodyEntries.add(entry('new'));
    push.mockClear();
    // Another tab signs in as b while a's sync is under way.
    vi.mocked(sb.storedUserId).mockReturnValue('b');
    vi.mocked(sb.currentUser).mockResolvedValueOnce({ id: 'a' }).mockResolvedValue({ id: 'b' });
    await syncNow();
    await syncNow();
    expect(sent()).toEqual([]);
    expect(await here()).toEqual([]);
    push.mockClear();
    await signIn('a');
    expect(sent()).toEqual(['new']);
  });
});

describe('the list of clients', () => {
  it("is kept and summed up when it's still wanted", async () => {
    vi.mocked(sb.mySpaces).mockResolvedValue([client('ann')]);
    const out = await clientOverview();
    expect(names()).toEqual(['ann']);
    expect(out.map((o) => o.summary !== undefined)).toEqual([true]);
  });

  it('is dropped if another account signed in while it was on its way', async () => {
    const list = heldList();
    const overview = clientOverview();
    await list.asked();
    signedIn('b');
    list.answer([client('ann')]);
    expect(await overview).toEqual([]);
    expect(names()).toEqual([]);
  });

  it('is still kept if the caller has gone, but no card is read', async () => {
    const list = heldList();
    const gone = new AbortController();
    const heard = vi.fn();
    const overview = clientOverview(Date.now(), { clients: heard, card: heard }, gone.signal);
    await list.asked();
    gone.abort();
    list.answer([client('ann')]);
    expect(await overview).toEqual([]);
    expect(names()).toEqual(['ann']);
    expect(heard).not.toHaveBeenCalled();
    expect(sb.supabaseTrainer.spaceRecords).not.toHaveBeenCalled();
  });

  it('is dropped if a newer one was set meanwhile', async () => {
    const older = heldList();
    const first = clientOverview();
    await older.asked();
    vi.mocked(sb.mySpaces).mockResolvedValueOnce([client('ann'), client('bob')]);
    await clientOverview();
    older.answer([client('ann')]);
    expect((await first).map((o) => o.space.name)).toEqual(['ann', 'bob']);
    expect(names()).toEqual(['ann', 'bob']);
  });

  it("is still asked for when what's waiting on the phone can't be read", async () => {
    vi.mocked(pendingCount).mockRejectedValueOnce(new Error('IndexedDB failed'));
    vi.mocked(sb.mySpaces).mockResolvedValue([client('ann')]);
    expect((await clientOverview()).map((o) => o.space.name)).toEqual(['ann']);
  });

  it("comes at once offline, without waiting for an expired session to be renewed", async () => {
    setSyncStatus({ spaces: [client('ann')] });
    // What supabase-js does: retries for many seconds before it gives up.
    vi.mocked(sb.currentUser).mockReturnValue(new Promise(() => {}));
    vi.stubGlobal('navigator', { onLine: false });
    expect((await clientOverview()).map((o) => o.space.name)).toEqual(['ann']);
    expect(sb.currentUser).not.toHaveBeenCalled();
  });

  it("isn't shown offline to another account than the one it was listed for", async () => {
    vi.mocked(sb.mySpaces).mockResolvedValue([client('ann')]);
    await clientOverview();
    vi.stubGlobal('navigator', { onLine: false });
    signedIn('b');
    expect(await clientOverview()).toEqual([]);
    expect(names()).toEqual([]);
  });

  it('is the last known one offline, with nothing read', async () => {
    vi.stubGlobal('navigator', { onLine: false });
    setSyncStatus({ spaces: [client('ann'), client('bob')] });
    const heard: string[] = [];
    const out = await clientOverview(Date.now(), { clients: () => {}, card: (c) => void heard.push(c.space.name) });
    expect(out).toEqual([{ space: client('ann') }, { space: client('bob') }]);
    expect(heard).toEqual(['ann', 'bob']);
    expect(sb.mySpaces).not.toHaveBeenCalled();
    expect(sb.supabaseTrainer.spaceRecords).not.toHaveBeenCalled();
    expect(sb.supabaseTrainer.sharedCheckIns).not.toHaveBeenCalled();
  });
});

describe('the shown space, when the list has news of it', () => {
  const shown = async () => (await storedSpace(db))?.name;
  const show = async (space: SpaceInfo) => {
    await setSetting(SHOWN_SPACE, JSON.stringify(space));
    setSyncStatus({ space });
  };

  it('goes even if the caller has gone by the time the list arrives', async () => {
    await show(client('ann'));
    await db.programs.put(program);
    const list = heldList();
    const gone = new AbortController();
    const overview = clientOverview(Date.now(), undefined, gone.signal);
    await list.asked();
    gone.abort();
    list.answer([]);
    await overview;
    expect(await shown()).toBeUndefined();
    expect(await db.programs.count()).toBe(0);
  });

  it('goes, with its records, if this account is no longer in it', async () => {
    await show(client('ann'));
    await db.programs.put(program);
    vi.mocked(sb.mySpaces).mockResolvedValue([]);
    await clientOverview();
    expect(await shown()).toBeUndefined();
    expect(getSyncStatus().space).toBeUndefined();
    expect(await db.programs.count()).toBe(0);
  });

  it('is brought up to date if it has changed', async () => {
    await show({ ...client('ann'), members: 1, inviteCode: 'abc' });
    vi.mocked(sb.mySpaces).mockResolvedValue([client('ann')]);
    await clientOverview();
    expect(getSyncStatus().space).toMatchObject({ members: 2 });
    expect(getSyncStatus().space?.inviteCode).toBeUndefined();
    expect((await storedSpace(db))?.members).toBe(2);
  });

  it('is left alone by a list asked for before the phone switched to it', async () => {
    await show(client('ann'));
    const list = heldList();
    const overview = clientOverview();
    await list.asked();
    await show(client('bob'));
    list.answer([client('ann')]);
    await overview;
    expect(await shown()).toBe('bob');
  });
});

describe('leaving a trainer', () => {
  const trainers: SpaceInfo = { ...client('T'), role: 'client' };
  // Made anew each time: a write marks the object it's given as unsynced.
  const log = (id = 'l'): SetLog => ({ id, createdAt: 1, updatedAt: 1, programId: 'p', exerciseId: 'e', setPlanId: 's', week: 1, date: 1, actualReps: 5, done: true });
  const pushed: string[] = [];

  beforeEach(async () => {
    pushed.length = 0;
    vi.stubGlobal('navigator', { onLine: true });
    vi.mocked(sb.supabaseRemote).mockReturnValue({ push: async (rows) => (pushed.push(...rows.map((r) => r.id)), []), pull: async () => [] });
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([trainers]);
    await setSetting(SHOWN_SPACE, JSON.stringify(trainers));
    setSyncStatus({ space: trainers });
    await syncNow();
    return async () => {
      await syncNow();
      vi.mocked(sb.supabaseRemote).mockImplementation(() => ({ push: async () => [], pull: async () => [] }));
      vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]);
      vi.mocked(sb.supabaseSpaces.leaveSpace).mockImplementation(async () => {});
    };
  });

  it('is refused if a set was logged after the sync before it; the set then goes up', async () => {
    // The library comes last in a sync, after it last checked that nothing waits to go up.
    await db.settings.delete('library.fetchedAt');
    vi.mocked(sb.libraryList).mockImplementationOnce(async () => (await db.setLogs.put(log()), []));
    await expect(leaveTrainer('T')).rejects.toThrow(/haven't synced yet/);
    expect(sb.supabaseSpaces.leaveSpace).not.toHaveBeenCalled();
    await syncNow();
    expect(await db.setLogs.get('l')).toMatchObject({ actualReps: 5 });
    expect(pushed).toEqual(['l']);
    // Trying again works.
    vi.mocked(sb.supabaseSpaces.leaveSpace).mockImplementationOnce(async () => void vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]));
    await leaveTrainer('T');
    expect(await storedSpace(db)).toBeUndefined();
  });

  it("takes no set logged while the server is being asked: it couldn't be sent any more", async () => {
    let logged: unknown;
    vi.mocked(sb.supabaseSpaces.leaveSpace).mockImplementationOnce(async () => {
      logged = await db.setLogs.put(log()).catch((e: unknown) => e);
      vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]);
    });
    await leaveTrainer('T');
    expect(logged).toMatchObject({ name: 'SpaceLoadingError' });
    expect(await storedSpace(db)).toBeUndefined();
    expect(await db.loadingNow()).toBeUndefined();
  });

  it('that fails leaves the space as it was, and sets can be logged again', async () => {
    await db.syncWrite(async () => void (await db.setLogs.put(log('old'))));
    vi.mocked(sb.supabaseSpaces.leaveSpace).mockRejectedValueOnce(new Error('Failed to fetch'));
    await expect(leaveTrainer('T')).rejects.toThrow(/Failed to fetch/);
    await syncNow();
    expect((await storedSpace(db))?.id).toBe('T');
    expect(await db.setLogs.get('old')).toBeDefined();
    await db.setLogs.put(log());
    await syncNow();
    expect(pushed).toEqual(['l']);
  });

  it('whose answer is lost takes no sets until a sync finds out it went through', async () => {
    let logged: unknown;
    vi.mocked(sb.supabaseSpaces.mySpaces).mockImplementation(async () => {
      if (vi.mocked(sb.supabaseSpaces.leaveSpace).mock.calls.length === 0) return [trainers];
      logged ??= await db.setLogs.put(log()).catch((e: unknown) => e);
      return [];
    });
    vi.mocked(sb.supabaseSpaces.leaveSpace).mockRejectedValueOnce(new Error('Failed to fetch'));
    await expect(leaveTrainer('T')).rejects.toThrow(/Failed to fetch/);
    await syncNow();
    expect(logged).toMatchObject({ name: 'SpaceLoadingError' });
    expect(await storedSpace(db)).toBeUndefined();
    expect(await db.loadingNow()).toBeUndefined();
  });
});

describe('a switch', () => {
  it.each([
    [deleteClientSpace, 'trainer'],
    [removeClient, 'trainer'],
    [newInviteCode, 'trainer'],
    [leaveTrainer, 'client'],
  ] as const)('rejects an action from an outdated screen before dispatch (%#)', async (act, role) => {
    const c = { ...client('C'), role };
    await setSetting(SHOWN_SPACE, JSON.stringify(c));
    setSyncStatus({ space: c });
    await expect(act('B')).rejects.toThrow(/space changed/);
    expect(sb.supabaseSpaces.deleteSpace).not.toHaveBeenCalled();
    expect(sb.supabaseSpaces.leaveSpace).not.toHaveBeenCalled();
    expect(sb.supabaseSpaces.removeClient).not.toHaveBeenCalled();
    expect(sb.supabaseSpaces.newInviteCode).not.toHaveBeenCalled();
    expect((await storedSpace(db))?.id).toBe('C');
  });

  it('dispatches a confirmed deletion once to the original space', async () => {
    vi.stubGlobal('navigator', { onLine: true });
    const b = client('B');
    await setSetting(SHOWN_SPACE, JSON.stringify(b));
    setSyncStatus({ space: b });
    await deleteClientSpace('B');
    expect(sb.supabaseSpaces.deleteSpace).toHaveBeenCalledTimes(1);
    expect(sb.supabaseSpaces.deleteSpace).toHaveBeenCalledWith('B');
    expect(await storedSpace(db)).toBeUndefined();
  });

  it.each(['C', 'B'])('never redirects a queued deletion after switching to a new generation of %s', async (next) => {
    const b = client('B');
    await setSetting(SHOWN_SPACE, JSON.stringify({ ...b, generation: 'original' }));
    setSyncStatus({ space: b });
    // At the runner's final online check, queue another tab's write ahead
    // of the lifecycle action. This tab continues to display B.
    let checks = 0;
    let switched: Promise<void> | undefined;
    vi.stubGlobal('navigator', {
      get onLine() {
        if (++checks === 2) switched = setSetting(SHOWN_SPACE, JSON.stringify({ ...client(next), generation: 'new' }));
        return true;
      },
    });
    const result = await deleteClientSpace('B').catch(error => error);
    expect(switched).toBeDefined();
    await switched;
    expect(sb.supabaseSpaces.deleteSpace).not.toHaveBeenCalled();
    expect(result).toBeInstanceOf(Error);
    expect((await storedSpace(db))?.id).toBe(next);
  });

  it('rechecks the destination when a delayed personal-space creation returns', async () => {
    const a = { ...client('A'), personal: true };
    const b = client('B');
    await db.programs.put(program);
    const life = spaceLifecycle(db, {
      ...sb.supabaseSpaces,
      async createSpace() {
        expect(Dexie.currentTransaction).toBeFalsy();
        // Another tab has already assigned the local programs to a personal space.
        await spaceLifecycle(db, sb.supabaseSpaces).settle([a]);
        return { ...a, id: 'stale' };
      },
    });
    await expect(life.settle([b])).rejects.toThrow(/space changed/);
    expect((await storedSpace(db))?.id).toBe('A');
    expect(await db.programs.get(program.id)).toMatchObject({ dirty: 1 });
  });

  it('does not clear a new destination when deletion of the old one returns', async () => {
    await setSetting(SHOWN_SPACE, JSON.stringify(client('B')));
    const life = spaceLifecycle(db, {
      ...sb.supabaseSpaces,
      async deleteSpace(id) {
        expect(id).toBe('B');
        await spaceLifecycle(db, sb.supabaseSpaces).switchTo({ ...client('A'), personal: true });
      },
    });
    await expect(life.deleteShown()).rejects.toThrow(/space changed/);
    expect((await storedSpace(db))?.id).toBe('A');
    expect(await db.loadingNow()).toEqual({ space: 'A' });
  });

  it('serializes a competing personal switch with the membership write, even without Web Locks', async () => {
    vi.stubGlobal('navigator', { onLine: true });
    const b = client('B');
    const a = { ...client('A'), personal: true };
    await setSetting(SHOWN_SPACE, JSON.stringify(b));
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValueOnce([b, a]);
    const sent: string[] = [];
    vi.mocked(sb.supabaseRemote).mockImplementation(space => ({
      push: async rows => { for (const row of rows) sent.push(space + '/' + row.id); return []; },
      pull: async () => [],
    }));
    // Queue a separate writer immediately before the refresh writes B. It must run
    // after the entire refresh transaction, never between its identity read and put.
    let switched: Promise<void> | undefined;
    const put = db.settings.put.bind(db.settings);
    const spy = vi.spyOn(db.settings, 'put').mockImplementation((row, key) => {
      if (row.key === SHOWN_SPACE && !switched) {
        switched = Dexie.ignoreTransaction(() => db.transaction('rw', db.settings, db.programs, async () => {
          await put({ key: SHOWN_SPACE, value: JSON.stringify({ ...a, generation: 'new' }) });
          await db.programs.put({ ...program, id: 'personal' });
        }));
        // A bare put can be delayed past the switch. Inside a writer that
        // interleaving is impossible, and waiting for the queued writer would deadlock.
        if (!Dexie.currentTransaction) return Dexie.Promise.resolve(switched).then(() => put(row, key));
      }
      return put(row, key);
    });
    try {
      await syncNow();
      expect(switched).toBeDefined();
      await switched;
      expect(sent).toEqual([]);
      expect((await storedSpace(db))?.id).toBe('A');
      expect(await db.programs.get('personal')).toMatchObject({ dirty: 1 });
      vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValueOnce([a, b]);
      await syncNow();
      expect(sent).toEqual(['A/personal']);
    } finally {
      spy.mockRestore();
      vi.mocked(sb.supabaseRemote).mockImplementation(() => ({ push: async () => [], pull: async () => [] }));
    }
  });

  it.each(['clear', 're-enter'])('rejects a prefetched page after another tab changes the destination (%s)', async (action) => {
    vi.stubGlobal('navigator', { onLine: true });
    const b = client('B');
    await setSetting(SHOWN_SPACE, JSON.stringify({ ...b, members: 1, generation: 'first' }));
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValueOnce([b]);
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    vi.mocked(sb.accountRemote.pull).mockImplementationOnce(async () => { await gate; return []; });
    const sent: string[] = [];
    vi.mocked(sb.supabaseRemote).mockImplementation((space) => ({
      push: async rows => { for (const row of rows) sent.push(space + '/' + row.id); return []; },
      pull: async after => space === 'B' && !after
        ? [{ kind: 'programs', id: program.id, data: program, updated_at: 1, rev: 1 }] : [],
    }));
    const sync = syncNow();
    try {
      await vi.waitFor(async () => expect((await storedSpace(db))?.members).toBe(2));
      await clearSpace(db);
      if (action === 're-enter') await setSetting(SHOWN_SPACE, JSON.stringify({ ...b, generation: 'second' }));
      release();
      await sync;
      // The run that hit the change is followed by one for the new destination: let it finish.
      await syncNow();
      expect(await db.programs.count()).toBe(0);
      expect(await db.settings.get(cursorKey('B'))).toBeUndefined();
      expect(await db.loadingNow()).toBeUndefined();
      expect(getSyncStatus().phase).not.toBe('idle');
      vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValueOnce([{ ...client('A'), personal: true }]);
      await syncNow();
      expect((await storedSpace(db))?.id).toBe('A');
      expect(sent).toEqual([]);
    } finally {
      release();
      await sync;
      vi.mocked(sb.supabaseRemote).mockImplementation(() => ({ push: async () => [], pull: async () => [] }));
    }
  });

  it('never uses a page asked for before another tab left the space and entered it again', async () => {
    vi.stubGlobal('navigator', { onLine: true });
    const b = client('B');
    const entered = (generation: string) => setSetting(SHOWN_SPACE, JSON.stringify({ ...b, generation }));
    await setSetting('account.type', 'trainer');
    await entered('first');
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([b]);
    let asked = 0;
    vi.mocked(sb.supabaseRemote).mockImplementation(() => ({
      push: async () => [],
      pull: async () => {
        if (asked++) return [];
        // Right behind the request, and before the list of spaces is asked for.
        void entered('second');
        return [{ kind: 'programs', id: program.id, data: program, updated_at: 1, rev: 1 }];
      },
    }));
    try {
      await syncNow();
      // It starts over for the space as it is now, without being asked.
      await vi.waitFor(() => expect(getSyncStatus().phase).toBe('idle'));
      expect(asked).toBeGreaterThan(1);
      expect(await db.programs.count()).toBe(0);
    } finally {
      vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([]);
      vi.mocked(sb.supabaseRemote).mockImplementation(() => ({ push: async () => [], pull: async () => [] }));
    }
  });

  it('waits for the cross-tab lock before reading the account or running sync', async () => {
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    const request = vi.fn(async (_key: string, task: () => Promise<void>) => {
      await gate;
      await task();
    });
    vi.stubGlobal('navigator', { onLine: true, locks: { request } });
    const pending = syncNow();
    expect(request).toHaveBeenCalledWith('workout-guy:sync', expect.any(Function));
    expect(sb.currentUser).not.toHaveBeenCalled();
    release();
    await pending;
    expect(sb.currentUser).toHaveBeenCalled();
  });

  it('syncs the new space once, though a sync was asked for while the old space sent what was waiting', async () => {
    // Shown: ann's space, fully loaded, with a program not yet sent.
    await setSetting(SHOWN_SPACE, JSON.stringify(client('ann')));
    await setSetting(cursorKey('ann'), JSON.stringify({ rev: 0, kinds: RECORD_KINDS }));
    await db.programs.put(program);
    vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValue([client('ann'), client('bob')]);
    const remotes: string[] = [];
    vi.mocked(sb.supabaseRemote).mockImplementation((space) => {
      remotes.push(space);
      return {
        push: async (rows) => {
          // Another edit's sync is asked for while this one is on its way.
          if (rows.length) void syncNow();
          return [];
        },
        pull: async () => [],
      };
    });
    try {
      await switchSpace(client('bob'));
      expect(remotes.filter((s) => s === 'ann').length).toBeGreaterThan(0);
      // One run of bob's space: the switch's own and the one asked for meanwhile are the same.
      expect(remotes.filter((s) => s === 'bob')).toEqual(['bob']);
    } finally {
      vi.mocked(sb.supabaseRemote).mockImplementation(() => ({ push: async () => [], pull: async () => [] }));
    }
  });
});

it('shares with the trainer on screen, or nobody, when another tab switches to another trainer', async () => {
  vi.stubGlobal('navigator', { onLine: true });
  const [tess, uma] = ['tess', 'uma'].map((name): SpaceInfo => ({ ...client(name), role: 'client' }));
  setSyncStatus({ space: tess });
  await setSetting(SHOWN_SPACE, JSON.stringify(uma));
  for (const share of [setBodyShare, setCheckInShare]) {
    const shared = share(true);
    // The status follows the switch while the tap is being handled.
    setSyncStatus({ space: uma });
    await expect(shared).rejects.toThrow(/space changed/);
    setSyncStatus({ space: tess });
  }
  expect(sb.setBodyShare).not.toHaveBeenCalled();
  expect(sb.setCheckInShare).not.toHaveBeenCalled();
});

it('what was started before a sign-out stops, even once the same account is back', async () => {
  const check = accountGuard('a');
  signedIn();
  await syncNow();
  signedIn('a');
  await syncNow();
  expect(check).toThrow(/account changed/);
});

describe('when another tab signs out', () => {
  const ann = { ...client('ann'), inviteCode: 'abc' };
  const signsOut = async (next?: string) => {
    signedIn(next);
    await spaceLifecycle(db, sb.supabaseSpaces).forget();
  };
  /** The lock: its `turn`th holder gets it once the other tab has done `first`. */
  const lock = (turn: number, first: () => Promise<void>) => {
    let n = 0;
    const request = async (_key: string, task: () => Promise<unknown>) => {
      if (++n === turn) await first();
      return task();
    };
    vi.stubGlobal('navigator', { onLine: true, locks: { request } });
  };
  const suggest = (name: string) => queueContribution({ name, metric: 'time', muscles: ['quads'], equipment: [] });
  beforeEach(() => vi.stubGlobal('navigator', { onLine: true }));

  it('a switch that waited for it opens nothing', async () => {
    lock(1, signsOut);
    await expect(switchSpace(ann)).rejects.toThrow(/account changed/);
    expect(await storedSpace(db)).toBeUndefined();
    expect(await db.loadingNow()).toBeUndefined();
  });

  it.each([
    ['added', () => addClient('ann')],
    ['joined', () => joinTrainer('abc')],
    ['made for my programs', openMyPrograms],
  ])('a space being %s is not opened', async (_how, act) => {
    const made = async () => {
      await signsOut();
      // This tab hears of it before the server's answer.
      await syncNow();
      return ann;
    };
    vi.mocked(sb.supabaseSpaces.createSpace).mockImplementationOnce(made);
    vi.mocked(sb.supabaseSpaces.joinSpace).mockImplementationOnce(made);
    await expect(act()).rejects.toThrow(/account changed/);
    expect(await storedSpace(db)).toBeUndefined();
    vi.mocked(sb.supabaseSpaces.createSpace).mockReset();
    vi.mocked(sb.supabaseSpaces.joinSpace).mockReset();
  });

  it.each([
    ['deletion', deleteAccount, 1],
    ['sign-out', signOut, 2],
  ] as const)('and someone else in, a %s that waited leaves them alone', async (_what, act, turn) => {
    lock(turn, async () => {
      await signsOut('b');
      await db.bodyEntries.put({ id: 'w-2026-12-01', date: '2026-12-01', weight: 180, unit: 'lb', createdAt: 1, updatedAt: 1 });
    });
    await expect(act()).rejects.toThrow(/account changed/);
    expect(sb.deleteAccount).not.toHaveBeenCalled();
    expect(sb.signOut).not.toHaveBeenCalled();
    expect(sb.forgetSession).not.toHaveBeenCalled();
    expect(await db.bodyEntries.count()).toBe(1);
  });

  it("no exercise suggestion goes up as the next account's, or is left here for it", async () => {
    await suggest('sled push');
    await suggest('sled drag');
    vi.mocked(sb.librarySubmit).mockImplementationOnce(async () => {
      await signsOut('b');
      throw new sb.LibraryError('permission denied', '42501');
    });
    await expect(refreshLibrary()).rejects.toThrow(/account changed/);
    expect(sb.librarySubmit).toHaveBeenCalledTimes(1);
    expect(await readOutbox()).toEqual([]);
  });

  it('its suggestions on the server are not shown to the next account', async () => {
    vi.mocked(sb.libraryList).mockImplementationOnce(async () => {
      await signsOut('b');
      return [{ id: 's', name: 'sled push', metric: 'time', muscles: ['quads'], equipment: [], status: 'pending', mine: true }];
    });
    await expect(refreshLibrary(true)).rejects.toThrow(/account changed/);
    expect(await readShared()).toEqual([]);
  });
});

it('keeps an exercise suggestion queued in another tab while an earlier one goes up', async () => {
  const suggest = (name: string) => queueContribution({ name, metric: 'time', muscles: ['quads'], equipment: [] });
  await suggest('sled push');
  vi.mocked(sb.librarySubmit).mockImplementationOnce(async () => {
    await suggest('sled drag');
    return [];
  });
  await refreshLibrary();
  expect((await readOutbox()).map((c) => c.name)).toEqual(['sled drag']);
});

describe('a backup while another tab changes what this phone shows', () => {
  const home = { ...client('home'), personal: true };
  const trainers: SpaceInfo = { ...client('T'), role: 'client' };
  /** The other tab: this phone now shows the trainer's space, with a program of theirs in it. */
  const switchAway = async () => {
    await clearSpace(db);
    await setSetting(SHOWN_SPACE, JSON.stringify(trainers));
    await db.syncWrite(async () => void (await db.programs.put({ ...program, id: 'theirs' })));
  };
  beforeEach(async () => {
    vi.stubGlobal('navigator', { onLine: true });
    await setSetting(SHOWN_SPACE, JSON.stringify(home));
    await db.programs.put({ ...program, id: 'mine' });
  });

  it("names the space it holds when the server can't be read after all", async () => {
    vi.mocked(sb.mySpaces).mockImplementationOnce(async () => {
      await switchAway();
      throw new Error('Failed to fetch');
    });
    const file = await makeBackup();
    expect(file.source).toBe('phone');
    // The trainer's own program isn't this client's training, so it stays out.
    expect(file.spaces).toMatchObject([{ id: 'T', role: 'client', personal: false, records: { programs: [] } }]);
  });

  it.each([
    ['is gone', [home]],
    ['has another role', [home, { ...trainers, role: 'trainer' as const }]],
  ])("stops, rather than save only what's on this phone, when a space it read %s by the end", async (_, now) => {
    vi.mocked(sb.mySpaces).mockResolvedValueOnce([home, trainers]).mockResolvedValueOnce(now);
    await expect(makeBackup()).rejects.toThrow('your spaces changed while it was being made. try again.');
  });

  it("stops while this phone still holds the last account's records", async () => {
    // Their session ended without a sign-out here, and this account's first sync hasn't run yet.
    await setSetting('account.owner', 'last');
    await expect(makeBackup()).rejects.toThrow(/account changed/);
  });

  it.each(['answers with the next account', 'answers nobody'])('stops if the account changes: the server %s', async (then) => {
    vi.mocked(sb.mySpaces).mockResolvedValueOnce([home]);
    // Requests go out as whoever is signed in by then.
    vi.mocked(sb.accountRemote.pull).mockImplementationOnce(async () => {
      if (then === 'answers nobody') {
        signedIn(undefined);
        await clearSpace(db);
        throw new Error('permission denied for table account_records');
      }
      signedIn('b');
      return [{ kind: 'bodyEntries', id: 'w-2026-12-01', rev: 1, updated_at: 1, data: { id: 'w-2026-12-01', date: '2026-12-01', weight: 180, unit: 'lb', createdAt: 1, updatedAt: 1 } as BodyEntry }];
    });
    try {
      await expect(makeBackup()).rejects.toThrow(/account changed/);
      expect(sb.accountRemote.pull).toHaveBeenCalledTimes(1);
    } finally {
      vi.mocked(sb.accountRemote.pull).mockImplementation(async () => []);
    }
  });

  it('stops if the account changes as the last answer comes in', async () => {
    vi.mocked(sb.mySpaces).mockResolvedValueOnce([home]).mockImplementationOnce(async () => {
      signedIn('b');
      return [home];
    });
    await expect(makeBackup()).rejects.toThrow(/account changed/);
  });
});

it('runs again when a goal conflict belongs to an earlier space generation', async () => {
  const home = { ...client('home'), personal: true };
  await setSetting(SHOWN_SPACE, JSON.stringify({ ...home, generation: 'first' }));
  vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValueOnce([home]).mockResolvedValueOnce([home]);
  const sync = vi.spyOn(engine, 'syncSpace').mockImplementationOnce(async () => {
    await setSetting(SHOWN_SPACE, JSON.stringify({ ...home, generation: 'second' }));
    throw new GoalConflict([]);
  });
  try {
    await syncNow();
    await vi.waitFor(() => expect(getSyncStatus().phase).toBe('idle'));
    expect(sync).toHaveBeenCalledTimes(2);
    expect(getSyncStatus().goalReview).toBeUndefined();
  } finally {
    sync.mockRestore();
  }
});

it('reviews a staged conflict through the runner and rechecks the stored account and the space before confirmation', async () => {
  const personal = { ...client('home'), personal: true };
  const day = TEST_TEMPLATE.days[0]!;
  const pid = await createFromTemplate({ ...TEST_TEMPLATE, days: [{ ...day, exercises: [day.exercises![1]!] }] }, 'synthetic');
  const plan = (await db.setPlans.where('programId').equals(pid).first())!;
  await db.settings.put(baseline(plan));
  await logSet(plan.id, { weight: 45, reps: 8 });
  await setSetting(SHOWN_SPACE, JSON.stringify({ ...personal, generation: 'first' }));
  await setSetting(SPACE_LOADING, JSON.stringify({ space: personal.id, local: [pid] }));
  const rows: Staged[] = [];
  for (const kind of ['programs', 'days', 'exercises', 'setPlans'] as const) {
    for (const row of await db.recordTable(kind).toArray()) {
      const data = row.id === plan.id
        ? { ...withoutSyncMark(row), override: { weight: 65, propagate: false }, updatedAt: plan.updatedAt + 1 }
        : withoutSyncMark(row);
      rows.push({ kind, id: row.id, data, rev: rows.length + 1, updated_at: data.updatedAt });
    }
  }
  await db.syncWrite(() => db.stage(rows));
  vi.mocked(sb.supabaseSpaces.mySpaces).mockResolvedValueOnce([personal]).mockResolvedValueOnce([personal]);
  await syncNow();
  const review = getSyncStatus().goalReview!;
  expect(review.conflict.blocked).toBeUndefined();
  expect(review.conflict.groups[0]?.sets[0]?.incoming.override?.weight).toBe(65);
  signedIn('another');
  await expect(confirmGoals(review, ['incoming'])).rejects.toThrow(/account changed/);
  expect(await db.staged.count()).toBe(rows.length);
  expect((await db.setPlans.get(plan.id))?.override).toBeUndefined();
  signedIn('a');
  // Another tab left the space and entered it again: this review is of what was here before.
  await setSetting(SHOWN_SPACE, JSON.stringify({ ...personal, generation: 'second' }));
  await expect(confirmGoals(review, ['incoming'])).rejects.toThrow(SpaceChanged);
  expect(await db.staged.count()).toBe(rows.length);
  await setSetting(SHOWN_SPACE, JSON.stringify({ ...personal, generation: 'first' }));
  await confirmGoals(review, ['incoming']);
  expect(getSyncStatus().goalReview).toBeUndefined();
  expect(getSyncStatus().phase).toBe('idle');
  expect((await db.setPlans.get(plan.id))?.override?.weight).toBe(65);
  expect(await db.staged.count()).toBe(0);
  expect(await db.setLogs.count()).toBe(1);
});
