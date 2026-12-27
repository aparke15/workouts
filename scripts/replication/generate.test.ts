import 'fake-indexeddb/auto';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { ACCOUNT_KINDS, RECORD_KINDS } from '../../src/domain/kinds';
import type { SavedTimer } from '../../src/domain/types';
import type { Remote } from '../../src/sync/replicator';
import { TestServer } from '../../src/sync/testRemote';
import { scenarios, serverTime } from './cases';
import { DIR, manifest, runStep, withPhone, type Fixture, type Reply, type Step } from './harness';

// Guard the cases even when deliberately replacing the committed expectations.
function checkCoverage({ name, registry, space, steps }: Fixture) {
  const pushes = (step: Step) => step.exchanges.flatMap(({ request }) => 'rpc' in request ? request.rows : []);
  if (name === 'registry') {
    for (const step of steps.slice(0, 2)) {
      const kinds = registry[step.set];
      expect(pushes(step).map((r) => r.kind)).toEqual(kinds);
      expect(step.expected.result).toEqual({ pushed: kinds.length, pulled: 0, refused: 0, changed: [] });
    }
    const account = steps[0]!;
    const sent = pushes(account).find((r) => r.kind === 'timers')!.data as SavedTimer;
    const replies = account.exchanges.flatMap(({ response }) => response === 'offline' ? [] : response);
    const echo = replies.find((r) => r.kind === 'timers')!.data as SavedTimer;
    expect(echo).toEqual(sent);
    expect(Object.keys(echo.timer.blocks[0]!)).not.toEqual(Object.keys(sent.timer.blocks[0]!));
  }
  if (name === 'space-catch-up') {
    const partial = steps[1]!.expected;
    expect(partial.settings[`sync.cursor:${space}`]).toEqual({
      rev: 2, kinds: registry.space, catchUp: { until: 3, known: registry.space.filter((k) => k !== 'days') },
    });
    expect(partial.rows.map((r) => r.data.id)).toEqual(['p', 'q', 'd']);
    expect(steps[2]!.expected.result).toMatchObject({ changed: [{ data: { id: 'r' } }] });
  }
  if (name === 'account-catch-up') {
    expect(steps[0]!.expected.result).toMatchObject({ changed: [{ kind: 'timers' }] });
    expect(steps[1]!.expected.result).toMatchObject({ changed: [{ kind: 'accountSettings' }] });
  }
  if (name === 'account-clock') {
    expect(steps.map((s) => s.expected.rows[0]!.data.updatedAt)).toEqual([serverTime, serverTime + 1]);
  }
  if (name === 'in-flight') {
    expect(steps.map((s) => s.expected.rows.filter((r) => r.dirty).map((r) => r.data.id))).toEqual([['a', 'b'], ['a'], []]);
    expect(steps[0]!.expected.result).toMatchObject({ changed: [{ data: { id: 'c' } }] });
  }
  if (name === 'refused-siblings') {
    expect(steps.map((s) => pushes(s).map((r) => r.id))).toEqual([['replace', 'retry', 'valid'], [], [], ['retry']]);
    expect(steps[0]!.expected.result).toMatchObject({ pushed: 1, refused: 2 });
    expect(steps[1]!.expected.result).toMatchObject({ pulled: 0 });
    expect(steps[2]!.expected.result).toMatchObject({ changed: [{ data: { id: 'replace' } }] });
    expect(steps[3]!.expected.result).toMatchObject({ pushed: 1, refused: 0 });
  }
}

async function generate(source: string) {
  const server = await TestServer.start();
  const files = new Map<string, string>();
  try {
    // Pin only the clock in this disposable PGlite instance. SQL still decides
    // whether to clamp a future timestamp and which version wins.
    await server.pg.exec(`create or replace function public.now_ms() returns bigint language sql stable as $$ select ${serverTime}::bigint $$`);
    for (const { name, client, steps } of scenarios) {
      // Each case has a fresh account and space. Revisions are shared across
      // both sets, but adding another case must not renumber this one.
      await server.pg.exec('alter sequence public.records_rev restart with 1');
      const trainer = await server.newUser('trainer');
      const space = await server.spaces(trainer).createSpace('Synthetic', !client);
      const user = client ? await server.newClient(space.inviteCode!) : trainer;
      const account = server.accountRemote(user);
      const records = server.remote(user, space.id);
      // Keep the schema's random UUIDs out of local keys and wire transcripts.
      const fixture: Fixture = {
        version: 1, source, serverTime, name, account: 'user-1', space: 'space-1',
        registry: { account: ACCOUNT_KINDS, space: RECORD_KINDS },
        steps: [],
      };

      await withPhone(name, async (d) => {
        for (const { peer = [], duringPush, interruptAfter, ...input } of steps) {
          const other: Remote = input.set === 'account' ? account : server.remote(trainer, space.id);
          for (const { kind, data } of peer) {
            expect(await other.push([{ kind, id: data.id, data, updated_at: data.updatedAt }])).toEqual([]);
          }

          const exchanges: Step['exchanges'] = [];
          let receivedPage = false;
          const expected = await runStep(d, fixture, input, async (request) => {
            let reply: Reply;
            if ('rpc' in request) {
              const remote: Remote = request.rpc === 'push_records' ? records : account;
              const response = await remote.push(request.rows);
              reply = duringPush && !exchanges.length ? { beforeReply: duringPush, response } : { response };
            } else if (interruptAfter && receivedPage) {
              reply = { response: 'offline' };
            } else {
              const remote: Remote = request.table === 'records' ? records : account;
              const limit = Math.min(request.limit, interruptAfter ?? Infinity);
              reply = { response: await remote.pull(request.after, limit, request.kinds) };
              receivedPage = true;
            }
            exchanges.push({ request, ...reply });
            return reply;
          });
          if (interruptAfter) expect(expected.result).toBe('offline');
          if (duringPush) expect(exchanges[0]?.beforeReply).toEqual(duringPush);
          fixture.steps.push({ ...input, exchanges, expected });
        }
      });
      checkCoverage(fixture);
      // Preserve object insertion order so jsonb's nested key reordering survives replay.
      files.set(`${name}.json`, JSON.stringify(fixture, null, 2) + '\n');
    }
    return files;
  } finally {
    await server.pg.close();
  }
}

const write = process.env['REPLICATION_WRITE'] === '1';
const git = (...args: string[]) => execFileSync('git', args, { encoding: 'utf8' }).trim();

it('generates identical replication fixtures twice and checks every committed byte', async () => {
  const { source } = manifest;
  expect(source).toMatch(/^(?!0{40}$)[0-9a-f]{40}$/);
  expect(manifest.steps).toEqual(Object.fromEntries(scenarios.map(({ name, steps }) => [name, steps.length])));
  if (write) {
    expect(git('status', '--porcelain', '--', 'src', 'supabase/schema.sql'), 'commit reference changes before recording').toBe('');
    expect(source, 'update v1-manifest.json before recording').toBe(git('log', '-1', '--format=%H', '--', 'src', 'supabase/schema.sql'));
  } else if (existsSync('.git') && git('rev-parse', '--is-shallow-repository') === 'false') {
    git('merge-base', '--is-ancestor', source, 'HEAD');
    expect(git('log', '-1', '--format=%H', source, '--', 'src', 'supabase/schema.sql')).toBe(source);
  }
  const first = await generate(source);
  const second = await generate(source);
  expect(first.size).toBe(scenarios.length);
  expect(second, 'nondeterministic replication fixtures').toEqual(first);
  if (write) mkdirSync(DIR, { recursive: true });
  for (const [file, contents] of first) {
    const path = join(DIR, file);
    if (write) writeFileSync(path, contents);
    expect(readFileSync(path, 'utf8'), `${file} drifted. Review before running pnpm replication:fixtures`).toBe(contents);
  }
  expect(readdirSync(DIR).sort()).toEqual([...first.keys()].sort());
}, 120_000);
