// Test-only bridge between the actual Swift SQLite replicator and the web
// tests' disposable PGlite. No client can provide an endpoint or a credential.
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { RECORD_KINDS, type RecordKind } from '../../db/db';
import type { PushRow } from '../replicator';
import { ReviewNeeded, type Decision } from './choice';
import type { GoalRemote } from './server';

type Request = { table: 'records'; kinds: RecordKind[]; after: number; limit: number }
  | { rpc: 'push_records'; version: number; rows: PushRow<RecordKind>[]; review?: Decision[] };

export interface Rehearsal {
  remote: GoalRemote;
  fixture: object;
  verify(snapshot: unknown): Promise<void>;
}

async function dispatch(remote: GoalRemote, request: Request) {
  if ('table' in request) {
    if (request.table !== 'records' || !request.kinds.every(k => RECORD_KINDS.includes(k))) throw new Error('wrong table');
    return remote.pull(request.after, request.limit, request.kinds);
  }
  if (request.rpc !== 'push_records' || request.version !== 2) throw new Error('update required');
  try {
    if (request.review) return await remote.decideAll(request.rows, request.review);
    return await remote.push(request.rows);
  } catch (error) {
    if (!(error instanceof ReviewNeeded)) throw error;
    return [{ kind: 'setPlans', id: error.pair.local.id, review: error.pair }];
  }
}

export async function runNative(modes: string[], prepare: (mode: string) => Promise<Rehearsal>) {
  const scratch = await mkdtemp(join(tmpdir(), 'workout-goals-'));
  let active: Rehearsal | undefined;
  let completed = 0;
  let failure: unknown;
  const listener = createServer(async (req, res) => {
    try {
      if (req.method !== 'POST' || req.headers['content-type'] !== 'application/json') throw new Error('unexpected request');
      let body = '';
      for await (const chunk of req.setEncoding('utf8')) {
        body += chunk;
        if (body.length > 1_000_000) throw new Error('unexpected payload size');
      }
      const payload = JSON.parse(body);
      let answer: unknown;
      if (req.url === '/next' && !active) {
        const mode = modes[completed];
        if (!mode) answer = { mode: 'done' };
        else {
          active = await prepare(mode);
          answer = { ...active.fixture, mode, owner: active.remote.account, space: active.remote.space };
        }
      } else if (req.url === '/verify' && active) {
        await active.verify(payload);
        active = undefined;
        completed++;
        answer = { ok: true };
      } else if (req.url === '/records' && active) {
        answer = await dispatch(active.remote, payload);
      } else throw new Error('unexpected rehearsal step');
      res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify(answer));
    } catch (error) {
      failure ??= error;
      res.writeHead(500).end();
    }
  });
  try {
    listener.listen(0, '127.0.0.1');
    await once(listener, 'listening');
    const address = listener.address();
    if (!address || typeof address === 'string') throw new Error('no loopback port');
    const swift = spawn('swift', [
      'test', '--package-path', 'ios/WorkoutKit', '--scratch-path', scratch,
      '-Xswiftc', '-DWORKOUT_GOAL_REHEARSAL', '--filter', 'MixedGoalTests',
    ], { stdio: 'inherit', env: { ...process.env, WORKOUT_GOAL_LOOPBACK_PORT: String(address.port) }, timeout: 300_000 });
    const [exit, signal] = await once(swift, 'close');
    if (failure) throw failure;
    if (exit !== 0 || completed !== modes.length || !completed) {
      throw new Error('Swift goal rehearsal stopped after ' + completed + ' cases (' + (signal ?? exit) + ')');
    }
  } finally {
    listener.closeAllConnections();
    listener.close();
    await rm(scratch, { recursive: true, force: true });
  }
}
