import 'fake-indexeddb/auto';
import { beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { db, newId, RECORD_KINDS, type RecordKind } from '../db/db';
import { loadProgram, type FullProgram } from '../db/repo';
import { createFromTemplate } from '../db/templates';
import { TEST_TEMPLATE } from '../db/testFixtures';
import { entriesOf } from '../domain/programState';
import type { Program, ProgramState } from '../domain/types';
import { assignToSpaces, type AssignServer } from './assign';
import type { Remote } from './replicator';
import { TestServer } from './testRemote';
import { START_TIMEOUT_MS } from './testServer';

/*
 * Assigning to several clients against the real schema (ADR 0001): each client's copy lands or
 * fails on its own.
 */

let server: TestServer;
let src: FullProgram;
beforeAll(async () => {
  server = await TestServer.start();
}, START_TIMEOUT_MS);
beforeEach(async () => {
  await db.delete();
  await db.open();
  src = (await loadProgram(await createFromTemplate(TEST_TEMPLATE, 'block')))!;
});

/** A trainer with `n` client spaces, as that trainer sees the server. */
async function trainerWith(n: number) {
  const trainer = await server.newUser('trainer');
  const spaces: string[] = [];
  for (let i = 0; i < n; i++) spaces.push((await server.spaces(trainer).createSpace(`client ${i}`)).id);
  const remote = (space: string): Remote<RecordKind> => server.remote(trainer, space);
  const programsOf = async (space: string) => {
    const rows = await remote(space).pull(0, 10_000, RECORD_KINDS);
    const of = <T,>(k: string) => rows.filter((r) => r.kind === k).map((r) => r.data as unknown as T);
    return entriesOf(of<Program>('programs'), of<ProgramState>('programStates'));
  };
  return { trainer, spaces, server: { remote, programsOf } satisfies AssignServer };
}

const opts = { name: 'for you', keepWeights: false, mode: 'activate' as const, now: Date.now, newId };

describe('assigning to several clients', () => {
  it('gives each client a copy and reports each as it finishes', async () => {
    const t = await trainerWith(3);
    const heard: string[] = [];
    const r = await assignToSpaces(src, t.spaces, opts, t.server, (space, error) => heard.push(error ? `${space} failed` : space));
    expect(r).toEqual({ ok: t.spaces, failed: [], promoted: [] });
    expect(heard.sort()).toEqual([...t.spaces].sort());
    for (const s of t.spaces) {
      const on = await t.server.programsOf(s);
      expect(on.map((e) => [e.program.name, e.status])).toEqual([['for you', 'active']]);
    }
  });

  it('carries on past a client who is gone, reporting who and why, and a retry gives the rest theirs', async () => {
    const t = await trainerWith(3);
    // The middle one's space was deleted (say on the trainer's other phone): not theirs any more.
    await server.spaces(t.trainer).deleteSpace(t.spaces[1]!);
    const r = await assignToSpaces(src, t.spaces, opts, t.server);
    expect(r.ok).toEqual([t.spaces[0], t.spaces[2]]);
    expect(r.failed).toHaveLength(1);
    expect(r.failed[0]).toMatchObject({ space: t.spaces[1], error: expect.stringMatching(/not a member/) });
    for (const s of [t.spaces[0]!, t.spaces[2]!]) expect((await t.server.programsOf(s)).map((e) => e.program.name)).toEqual(['for you']);

    // A flaky connection: the first push to one client fails, the retry lands.
    const u = await trainerWith(2);
    let failOnce = true;
    const flaky: AssignServer = {
      ...u.server,
      remote: (space) => {
        const inner = u.server.remote(space);
        return {
          ...inner,
          push: async (rows) => {
            if (space === u.spaces[0] && failOnce) {
              failOnce = false;
              throw new TypeError('Failed to fetch');
            }
            return inner.push(rows);
          },
        };
      },
    };
    const first = await assignToSpaces(src, u.spaces, opts, flaky);
    expect(first.failed).toEqual([{ space: u.spaces[0], error: "couldn't reach the server" }]);
    expect(await u.server.programsOf(u.spaces[0]!)).toEqual([]); // nothing of a cut-off copy shows
    const retry = await assignToSpaces(src, first.failed.map((f) => f.space), opts, flaky);
    expect(retry).toEqual({ ok: [u.spaces[0]], failed: [], promoted: [] });
    expect((await u.server.programsOf(u.spaces[0]!)).map((e) => e.program.name)).toEqual(['for you']);
  });

  it("never sends the trainer's tags", async () => {
    const t = await trainerWith(1);
    await assignToSpaces({ ...src, program: { ...src.program, tags: ['private label'] } }, t.spaces, opts, t.server);
    const [copy] = await t.server.programsOf(t.spaces[0]!);
    expect(copy!.program.tags).toBeUndefined();
  });

  it("reports which clients got it as current for want of one to queue it after", async () => {
    const t = await trainerWith(2);
    await assignToSpaces(src, [t.spaces[0]!], opts, t.server);
    const r = await assignToSpaces(src, t.spaces, { ...opts, name: 'next block', mode: 'next' }, t.server);
    expect(r.promoted).toEqual([t.spaces[1]]);
  });
});
