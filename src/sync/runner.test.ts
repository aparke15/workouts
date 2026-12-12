import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { pendingCount } from './engine';
import { clientOverview } from './runner';
import { getSyncStatus, setSyncStatus, type SpaceInfo } from './status';
import * as sb from './supabase';

/*
 * What the runner does around the clients overview: whose list of spaces it keeps, and what it
 * does when it can't ask. The server is stood in for, so its answers can be held back.
 */

vi.mock('./config', () => ({ syncConfigured: () => true }));
vi.mock('./engine', async (original) => {
  const engine = await original<typeof import('./engine')>();
  return { ...engine, pendingCount: vi.fn(engine.pendingCount) };
});
vi.mock('./supabase', () => ({
  currentUser: vi.fn(),
  mySpaces: vi.fn(),
  supabaseSpaces: {},
  supabaseTrainer: { spaceRecords: vi.fn(async () => []), sharedCheckIns: vi.fn(async () => []), sharedBodyEntries: vi.fn(async () => []) },
}));

const client = (name: string): SpaceInfo => ({ id: name, name, role: 'trainer', personal: false, members: 2 });
const names = () => (getSyncStatus().spaces ?? []).map((s) => s.name);
const signedIn = (id?: string) => vi.mocked(sb.currentUser).mockResolvedValue(id ? { id } : null);

/** The next list of spaces, answered when the test says. */
function heldList() {
  let answer = (_: SpaceInfo[]) => {};
  vi.mocked(sb.mySpaces).mockReturnValueOnce(new Promise((r) => (answer = r)));
  const asked = () => vi.waitFor(() => expect(sb.mySpaces).toHaveBeenCalled());
  return { asked, answer: (spaces: SpaceInfo[]) => answer(spaces) };
}

beforeEach(() => {
  vi.clearAllMocks();
  vi.unstubAllGlobals();
  signedIn('a');
  setSyncStatus({ spaces: undefined });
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

  it('is dropped if the caller has gone, and no card is read', async () => {
    const list = heldList();
    const gone = new AbortController();
    const heard = vi.fn();
    const overview = clientOverview(Date.now(), { clients: heard, card: heard }, gone.signal);
    await list.asked();
    gone.abort();
    list.answer([client('ann')]);
    expect(await overview).toEqual([]);
    expect(names()).toEqual([]);
    expect(heard).not.toHaveBeenCalled();
    expect(sb.supabaseTrainer.spaceRecords).not.toHaveBeenCalled();
  });

  it('is dropped if a newer one was set meanwhile', async () => {
    const list = heldList();
    const overview = clientOverview();
    await list.asked();
    setSyncStatus({ spaces: [client('ann'), client('bob')] });
    list.answer([client('ann')]);
    expect((await overview).map((o) => o.space.name)).toEqual(['ann', 'bob']);
    expect(names()).toEqual(['ann', 'bob']);
  });

  it("is still asked for when what's waiting on the phone can't be read", async () => {
    vi.mocked(pendingCount).mockRejectedValueOnce(new Error('IndexedDB failed'));
    vi.mocked(sb.mySpaces).mockResolvedValue([client('ann')]);
    expect((await clientOverview()).map((o) => o.space.name)).toEqual(['ann']);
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
