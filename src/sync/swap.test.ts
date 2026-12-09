import 'fake-indexeddb/auto';
import { beforeAll, describe, expect, it } from 'vitest';
import { LiftDB, db as appDb } from '../db/db';
import { loadProgram } from '../db/repo';
import { quickSwap } from '../db/swap';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { CLIENT_WRITABLE, pendingCount, syncOnce } from './engine';
import { refusedRecords } from './replicator';
import { SteeredRemote, TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);

describe('a quick swap in a trainer’s space', () => {
  it("is the client's to make: nothing refused, and the trainer sees it", async () => {
    const s = await server.newSpace();
    const trainerRemote = new SteeredRemote(server.remote(s.trainer, s.space));
    const clientRemote = new SteeredRemote(server.remote(await server.newClient(s.inviteCode), s.space));

    // The trainer writes the program (on this phone's database), then the phone becomes the client's.
    await appDb.delete();
    await appDb.open();
    const pid = await createFromTemplate(TEST_TEMPLATE, "trainer's block");
    await syncOnce(appDb, trainerRemote, s.space);
    await appDb.delete();
    await appDb.open();
    await syncOnce(appDb, clientRemote, s.space, { writable: CLIENT_WRITABLE });

    const full = (await loadProgram(pid))!;
    const press = full.exercises.find((e) => e.name === 'overhead press')!;
    const nid = await quickSwap(press.id, 1, 'landmine press');
    await syncOnce(appDb, clientRemote, s.space, { writable: CLIENT_WRITABLE });
    expect(await refusedRecords(appDb)).toEqual([]);
    expect(await pendingCount(appDb)).toBe(0);

    const trainer = new LiftDB('trainer-phone');
    await syncOnce(trainer, trainerRemote, s.space);
    expect(await trainer.exercises.get(nid)).toMatchObject({ name: 'landmine press', swapOf: press.id, activeFromWeek: 1, activeUntilWeek: 1 });
    expect((await trainer.exercises.get(press.id))!.weekSetCounts).toEqual({ 1: 0 });
  });
});
