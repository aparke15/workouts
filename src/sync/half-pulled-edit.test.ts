import 'fake-indexeddb/auto';
import { expect, it } from 'vitest';
import { LiftDB, SpaceLoadingError, db, type RecordKind } from '../db/db';
import { changeSetCount, logSet, setGoalOverride, regenerate } from '../db/repo';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { createFromTemplate } from '../db/templates';
import { syncOnce, syncSpace, type SyncResult } from './engine';
import { clearSpace } from './spaceLifecycle';
import type { Remote } from './replicator';
import { TestServer } from './testRemote';

/*
 * From perf/prototypes/half-pulled-edit.test.ts.txt (PR #93): an edit made between two pages of a
 * space's first pull regenerated the program from part of its set plans, and the ones it made
 * anew won over the real ones on every device. The edit is now refused below the screens.
 */

/** What the sync run does after each round. */
const settle = async (r: SyncResult) => {
  for (const c of r.changedPrograms) await regenerate(c);
};

it('an edit on a half-pulled program is refused, and the goal set by hand survives', async () => {
  const server = await TestServer.start();
  const s = await server.newSpace();
  const remote = server.remote(s.trainer, s.space);
  const pid = await createFromTemplate(TEST_TEMPLATE, 't');
  await syncOnce(db, remote, s.space); // structure and plans go up first, as when a trainer builds it
  const ex = (await db.exercises.where('programId').equals(pid).toArray()).find((e) => e.name === 'overhead press')!;
  // The trainer sets week 4's goal by hand; the client has logged week 1.
  await setGoalOverride(`${ex.id}:w4:s1`, { weight: 80, reps: 5 }, 'week');
  for (const n of [1, 2, 3]) await logSet(`${ex.id}:w1:s${n}`, { weight: 45, reps: 12 });
  await syncOnce(db, remote, s.space);
  await new Promise((r) => setTimeout(r, 20));
  const before = await db.setPlans.get(`${ex.id}:w4:s1`);

  await clearSpace(db); // the phone switches back to this space; the pull comes in pages
  // Real pages are 1000 rows. 40 is enough for the program and its exercises to arrive before most goals.
  let calls = 0;
  const paged: Remote<RecordKind> = {
    push: (r) => remote.push(r),
    async pull(after, limit, kinds) {
      calls++;
      if (calls === 2) {
        // Between pages someone adds a set to the exercise on screen.
        expect(await db.setPlans.get(`${ex.id}:w4:s1`)).toBeUndefined();
        await expect(changeSetCount(ex.id, 1, 1, 'future')).rejects.toThrow(SpaceLoadingError);
      }
      return remote.pull(after, calls === 1 ? 40 : limit, kinds);
    },
  };
  await syncSpace(db, paged, s.space, { settle });
  expect(calls).toBeGreaterThan(2);
  expect(db.loadingSpace).toBe(false);
  // Loaded, the same edit goes through, and the goal set by hand stays.
  await changeSetCount(ex.id, 1, 1, 'future');
  await syncSpace(db, remote, s.space, { settle });

  const other = new LiftDB('other-phone');
  await syncOnce(other, remote, s.space);
  const after = await other.setPlans.get(`${ex.id}:w4:s1`);
  expect(after?.override).toEqual(before?.override);
  expect((await other.exercises.get(ex.id))?.weekSetCounts[1]).toBe(ex.defaultSets + 1);
}, 60_000);
