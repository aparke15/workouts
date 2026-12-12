import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { db } from '../db/db';
import { spaceLifecycle } from './spaceLifecycle';
import { AccountChanged, spaceList } from './spaceList';
import type { SpaceServer } from './spaceServer';
import { getSyncStatus, setSyncStatus, type SpaceInfo } from './status';

/*
 * The list of spaces held in memory, with both that write it: a sync (the space lifecycle's
 * refresh) and the clients overview (which asks the list itself). Answers come back when the test
 * says, in either order.
 */

const space = (name: string): SpaceInfo => ({ id: name, name, role: 'trainer', personal: false, members: 2 });
const names = () => getSyncStatus().spaces?.map((s) => s.name);

/** Requests for the list, each answered by hand, in the order they were made. */
function server() {
  const answers: ((spaces: SpaceInfo[]) => void)[] = [];
  const mySpaces = vi.fn(() => new Promise<SpaceInfo[]>((r) => answers.push(r)));
  return {
    mySpaces,
    asked: (n: number) => vi.waitFor(() => expect(mySpaces).toHaveBeenCalledTimes(n)),
    answer: (i: number, ...spaces: string[]) => answers[i]!(spaces.map(space)),
  };
}

let account: string | undefined;

/** A phone whose sync and overview ask the same server through the same list. */
function phone() {
  const s = server();
  const list = spaceList(async () => account);
  const life = spaceLifecycle(db, { mySpaces: s.mySpaces } as Partial<SpaceServer> as SpaceServer, list);
  return { ...s, list, sync: () => life.refresh(), overview: () => list.ask(s.mySpaces) };
}

beforeEach(async () => {
  await db.delete();
  await db.open();
  account = 'a';
  setSyncStatus({ accountId: undefined, spaces: undefined, space: undefined });
});

describe('an older answer and a newer one', () => {
  it("the older sync first: the overview's newer list is still taken", async () => {
    const p = phone();
    const sync = p.sync();
    await p.asked(1);
    const overview = p.overview();
    await p.asked(2);
    p.answer(0, 'ann');
    await sync;
    expect(names()).toEqual(['ann']);
    p.answer(1, 'ann', 'bob');
    expect((await overview).newest()).toBe(true);
    expect(names()).toEqual(['ann', 'bob']);
  });

  it("the older sync last: it doesn't replace the overview's list, and works from it", async () => {
    const p = phone();
    const sync = p.sync();
    await p.asked(1);
    const overview = p.overview();
    await p.asked(2);
    p.answer(1, 'ann', 'bob');
    await overview;
    p.answer(0, 'ann');
    expect((await sync).spaces.map((s) => s.name)).toEqual(['ann', 'bob']);
    expect(names()).toEqual(['ann', 'bob']);
  });

  it("an overview's older list doesn't replace a sync's either", async () => {
    const p = phone();
    const overview = p.overview();
    await p.asked(1);
    const sync = p.sync();
    await p.asked(2);
    p.answer(1, 'ann', 'bob');
    await sync;
    p.answer(0, 'ann');
    expect((await overview).newest()).toBe(false);
    expect(names()).toEqual(['ann', 'bob']);
  });
});

describe('a change of account', () => {
  it('drops the list at once', async () => {
    const p = phone();
    p.list.signedIn('a');
    setSyncStatus({ spaces: [space('ann')] });
    p.list.signedIn('a');
    expect(names()).toEqual(['ann']);
    p.list.signedIn('b');
    expect(getSyncStatus()).toMatchObject({ accountId: 'b', spaces: undefined });
  });

  it.each(['sync', 'overview'] as const)('drops an answer from an earlier session: the %s asked', async (who) => {
    const p = phone();
    const answer = p[who]();
    await p.asked(1);
    // Signed out and in as someone else, not yet announced.
    account = 'b';
    p.answer(0, 'ann');
    await expect(answer).rejects.toBeInstanceOf(AccountChanged);
    expect(names()).toBeUndefined();
  });

  it('drops an answer from before the same account signed out and back in', async () => {
    const p = phone();
    const answer = p.overview();
    await p.asked(1);
    p.list.signedIn(undefined);
    p.list.signedIn('a');
    p.answer(0, 'ann');
    await expect(answer).rejects.toBeInstanceOf(AccountChanged);
    expect(names()).toBeUndefined();
  });
});
