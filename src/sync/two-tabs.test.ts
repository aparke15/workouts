import 'fake-indexeddb/auto';
import Dexie from 'dexie';
import { expect, it, vi } from 'vitest';
import { LiftDB, SHOWN_SPACE, SpaceChanged, db, setSetting, type AccountKind, type RecordKind } from '../db/db';
import { applyRestore, localLookup, previewRestore } from '../db/backup';
import { regenerate } from '../db/repo';
import { undoable } from '../db/undo';
import type { BaseRecord, BodyEntry, Day, Exercise, NoteReply, Program, SetLog } from '../domain/types';
import { syncAccount } from './account';
import { CLIENT_WRITABLE, cursorKey, syncSpace, type SpaceSyncOptions } from './engine';
import type { Remote, RemoteRow, SyncKind } from './replicator';
import { clearSpace, sendKept, spaceLifecycle } from './spaceLifecycle';
import { AccountChanged } from './spaceList';
import type { SpaceServer } from './spaceServer';
import type { SpaceInfo } from './status';

/*
 * Two tabs share one database. Between any two of this tab's writes the other can switch spaces,
 * sign out or sign in as someone else, so what was checked before a write may no longer hold when
 * it's made. Here the other tab acts right before each write in turn, and from then on this tab
 * may change nothing and send nothing. (Answers that arrive late: e2e/s4/two-tabs.check.ts.)
 */

const ann: SpaceInfo = { id: 'ann', name: 'ann', role: 'trainer', personal: false, members: 2 };
const bob: SpaceInfo = { ...ann, id: 'bob', name: 'bob' };
const base = { createdAt: 1, updatedAt: 1 };
const program: Program = { ...base, id: 'p', name: 'block', weeks: 1, notes: '', isTemplate: false };
const day: Day = { ...base, id: 'd', programId: 'p', name: 'day', type: 'strength', order: 0 };
const exercise: Exercise = {
  ...base, id: 'e', programId: 'p', dayId: 'd', name: 'lift', order: 0, metric: 'reps_only', repRange: '8-12', defaultSets: 1, restSeconds: 60,
  progression: { type: 'none', increment: 0, unit: 'lb' }, weekSetCounts: {}, activeFromWeek: 1,
};
const log: SetLog = { ...base, id: 'l', programId: 'p', exerciseId: 'e', setPlanId: 'e:w1:s1', week: 1, date: 1, done: true, actualReps: 8 };
/** A client may not send these. */
const reply: NoteReply = { ...base, id: 'r', programId: 'p', exerciseId: 'e', week: 1, text: 'good' };
const weighIn: BodyEntry = { ...base, id: 'w-2026-12-01', date: '2026-12-01', weight: 180, unit: 'lb' };

const row = <K extends SyncKind>(kind: K, data: BaseRecord, rev: number): RemoteRow<K> => ({ kind, id: data.id, data, updated_at: data.updatedAt, rev });

/** Who is signed in, as every tab can tell. */
let account: string | undefined;
const checkAccount = () => {
  if (account !== 'a') throw new AccountChanged();
};
let sent: string[];
const remote = <K extends SyncKind>(rows: RemoteRow<K>[]): Remote<K> => ({
  push: async (list) => (sent.push(...list.map((r) => r.id)), []),
  pull: async (after) => rows.filter((r) => r.rev > after),
});
const theirs = remote<RecordKind>([row('programs', { ...program, updatedAt: 2 }, 1), row('days', { ...day, updatedAt: 2 }, 2), row('exercises', { ...exercise, updatedAt: 2 }, 3)]);

const server = {
  mySpaces: async () => [{ ...ann, name: 'ann b.' }, bob],
  deleteSpace: async () => {},
  leaveSpace: async () => {},
  removeClient: async () => ({ ...ann, members: 1 }),
} as Partial<SpaceServer> as SpaceServer;
const life = spaceLifecycle(db, server);

/** The space's records. They have the same ids in every space here, as when one backup is restored to two. */
async function records(d: LiftDB) {
  await d.programs.put({ ...program });
  await d.days.put({ ...day });
  await d.exercises.put({ ...exercise });
  await d.setLogs.put({ ...log });
  await d.noteReplies.put({ ...reply });
}
/** The phone shows `space`, with records it hasn't sent. */
async function shows(d: LiftDB, space: SpaceInfo, generation: string) {
  await clearSpace(d);
  await setSetting(SHOWN_SPACE, JSON.stringify({ ...space, generation }), d);
  await records(d);
}
/** As if it had sent them. */
const nothingWaiting = () => db.syncWrite(() => records(db));

const other = new LiftDB(db.name);
const switches = () => shows(other, bob, 'second');
const reenters = () => shows(other, ann, 'second');
const signsOut = async () => {
  account = undefined;
  await spaceLifecycle(other, server).forget();
};
/** The last session ended on its own, so what this phone holds isn't the next account's yet. */
const signsIn = async () => void (account = 'b');

const dump = async () => Object.fromEntries(await Promise.all(other.tables.map(async (t) => [t.name, await t.toArray()] as const)));
const settle: SpaceSyncOptions['settle'] = async (r) => {
  for (const id of r.changedPrograms) await regenerate(id);
};
const restored: Program = { ...program, name: 'restored', updatedAt: 3 };
const restorePlan = async () => previewRestore(await localLookup(db, ann), { records: { programs: [restored] } }, {});

/** A set that `a` logged for ann and hadn't sent when someone else signed in here. */
const setAside = () => setSetting('account.kept:a', JSON.stringify({ rows: [], spaces: { ann: [{ kind: 'setLogs', data: log }] } }));
const sendsKept = () => sendKept(db, 'a', [ann], () => theirs, checkAccount);

/** What this tab does (`work` gets it as far as starting), and what the other can do meanwhile. */
const WORK: Record<string, { work: () => Promise<() => Promise<unknown>>; acts: (() => Promise<void>)[] }> = {
  'the first load of a space, beside programs made here': {
    work: async () => () => syncSpace(db, theirs, 'ann', { checkAccount, settle }),
    acts: [switches, reenters, signsOut, signsIn],
  },
  "a client's sync": {
    work: async () => {
      await setSetting(cursorKey('ann'), JSON.stringify({ rev: 1, kinds: [] }));
      return () => syncSpace(db, theirs, 'ann', { checkAccount, settle, writable: CLIENT_WRITABLE });
    },
    acts: [switches, reenters, signsOut, signsIn],
  },
  "a sync of the account's own records": {
    work: async () => {
      await db.bodyEntries.put(weighIn);
      return () => syncAccount(db, remote<AccountKind>([row('bodyEntries', { ...weighIn, id: 'w-2026-12-02', date: '2026-12-02' } as BodyEntry, 1)]), 'a', checkAccount);
    },
    acts: [signsOut, signsIn],
  },
  "sending an account's set-aside records": { work: async () => (await setAside(), sendsKept), acts: [signsOut, signsIn] },
  'a restore': {
    work: async () => {
      const plan = await restorePlan();
      return () => applyRestore(plan, undefined, checkAccount);
    },
    acts: [switches, reenters, signsOut, signsIn],
  },
  'an undo': {
    work: async () => {
      await regenerate('p');
      const plan = await restorePlan();
      return (await undoable(() => applyRestore(plan))).undo;
    },
    acts: [switches, reenters, signsOut],
  },
  'a switch': { work: async () => (await nothingWaiting(), () => life.switchTo({ ...bob, id: 'cleo' })), acts: [switches, reenters, signsOut] },
  'a refresh of the spaces': { work: async () => () => life.refresh(), acts: [switches, reenters, signsOut] },
  'a deletion': { work: async () => () => life.deleteShown(), acts: [switches, reenters, signsOut] },
  'removing a client': { work: async () => () => life.removeClient(), acts: [switches, reenters, signsOut] },
  'leaving a trainer': {
    work: async () => {
      await setSetting(SHOWN_SPACE, JSON.stringify({ ...ann, role: 'client', generation: 'first' }));
      await nothingWaiting();
      return () => life.leave();
    },
    acts: [switches, reenters, signsOut],
  },
};

it.each(Object.keys(WORK))('%s: changes and sends nothing once another tab has switched spaces, signed out or signed in', async (name) => {
  const { work, acts } = WORK[name]!;
  for (const act of acts) {
    // Until it gets through with no write left for the other tab to come before.
    for (let turn = 0, stopped = true; stopped; turn++) {
      account = 'a';
      await db.delete();
      await db.open();
      await shows(db, ann, 'first');
      const run = await work();
      sent = [];
      let left: unknown;
      let writes = 0;
      const transaction = db.transaction.bind(db) as (...args: unknown[]) => Promise<unknown>;
      const spy = vi.spyOn(db, 'transaction').mockImplementation((async (...args: unknown[]) => {
        if (args[0] === 'rw' && !Dexie.currentTransaction && writes++ === turn) {
          await act();
          left = await dump();
          sent = [];
        }
        return transaction(...args);
      }) as never);
      const error = await run().then(() => undefined, (e: unknown) => e);
      spy.mockRestore();
      stopped = left !== undefined;
      const at = `${act.name}, before write ${turn + 1}`;
      if (!stopped) expect(error, at).toBeUndefined();
      else {
        expect(await dump(), at).toEqual(left);
        expect(sent, at).toEqual([]);
      }
    }
  }
});

it("an account's set-aside records are never sent as the next one", async () => {
  await setAside();
  await signsIn();
  sent = [];
  await expect(sendsKept()).rejects.toThrow(AccountChanged);
  expect(sent).toEqual([]);
});

it('a first load stays unfinished if someone else signs in while it settles', async () => {
  account = 'a';
  await clearSpace(db);
  await setSetting(SHOWN_SPACE, JSON.stringify({ ...ann, generation: 'first' }));
  await expect(syncSpace(db, theirs, 'ann', { checkAccount, settle: signsIn })).rejects.toThrow(AccountChanged);
  expect(await db.loadingNow()).toEqual({ space: 'ann' });
});

it("only the space that's shown is synced", async () => {
  await shows(db, bob, 'first');
  await expect(syncSpace(db, theirs, 'ann')).rejects.toThrow(SpaceChanged);
});

it('no restore is planned from a screen that still shows the space another tab left', async () => {
  await shows(db, bob, 'first');
  await expect(localLookup(db, ann)).rejects.toThrow(SpaceChanged);
});
