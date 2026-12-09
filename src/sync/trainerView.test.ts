import { beforeAll, describe, expect, it } from 'vitest';
import type { AccountKind, RecordKind } from '../db/db';
import type { BaseRecord, ID } from '../domain/types';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS, asUser } from './testServer';
import { trainerView } from './trainerView';

/*
 * The trainer view against the real schema (ADR 0001): what a trainer reads of each client's
 * space, and of what the client shares, without loading the space.
 */

let server: TestServer;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);

const T = Date.now() - 60_000;
const rec = <K extends string>(kind: K, id: string, data: object) => ({ kind, id, data: { id, createdAt: T, updatedAt: T, ...data } as BaseRecord, updated_at: T });
const program = (id: string, name: string) => rec('programs', id, { name, weeks: 6, notes: '', isTemplate: false });
const state = (programId: string, status: string) => rec('programStates', `s-${programId}`, { programId, status });

/** A trainer with one client, and ways to write as each. */
async function client() {
  const { space, trainer, inviteCode } = await server.newSpace();
  const who = await server.newClient(inviteCode);
  return {
    space,
    trainer,
    client: who,
    view: trainerView(server.trainer(trainer)),
    writeSpace: (...rows: ReturnType<typeof rec<RecordKind>>[]) => server.remote(trainer, space).push(rows),
    writeAccount: (...rows: ReturnType<typeof rec<AccountKind>>[]) => server.accountRemote(who).push(rows),
    share: (what: 'body' | 'check_in', on = true) => asUser(server.pg, who, (tx) => tx.query(`select public.set_${what}_share($1, $2)`, [space, on])),
  };
}

const names = (entries: { program: { name: string }; status: string }[]) => entries.map((e) => [e.program.name, e.status]).sort();

describe('a client’s programs', () => {
  it('gives every program in the space with its state, without loading the space', async () => {
    const c = await client();
    await c.writeSpace(program('a', 'block a'), program('b', 'block b'), state('a', 'active'), state('b', 'inactive'));
    expect(names(await c.view.programs(c.space))).toEqual([
      ['block a', 'active'],
      ['block b', 'inactive'],
    ]);
  });

  it('drops a row that is not a sane record, and nothing throws', async () => {
    const c = await client();
    await c.writeSpace(program('a', 'block a'), state('a', 'active'));
    await server.ownerWrite(c.space, { kind: 'programs', id: 'junk', data: { id: 'junk', updatedAt: T, name: 42 }, updated_at: T });
    expect(names(await c.view.programs(c.space))).toEqual([['block a', 'active']]);
  });
});

describe('a client’s body weight', () => {
  const entry = (id: ID, date: string, weight: number) => rec('bodyEntries', id, { date, weight, unit: 'lb' });

  it('is nothing until the client shares it, then their checked entries', async () => {
    const c = await client();
    await c.writeAccount(entry('w1', '2026-12-01', 150), entry('w2', '2026-12-02', 149));
    await server.ownerWriteAccount(c.client, { kind: 'bodyEntries', id: 'junk', data: { id: 'junk', updatedAt: T, date: 'tuesday', unit: 'lb' }, updated_at: T });
    expect(await c.view.bodyEntries(c.space)).toEqual([]);

    await c.share('body');
    expect((await c.view.bodyEntries(c.space)).map((e) => [e.date, e.weight]).sort()).toEqual([
      ['2026-12-01', 150],
      ['2026-12-02', 149],
    ]);
  });
});
