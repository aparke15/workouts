// In-process test transport only. Never imported by the site or a migration.
import { readFileSync } from 'node:fs';
import type { RecordKind } from '../../db/db';
import type { RemoteRow, Remote, PushRow } from '../replicator';
import type { TestServer } from '../testRemote';
import { asUser } from '../testServer';
import { isDeepStrictEqual } from 'node:util';
import { isValidRecord } from '../../domain/validate';
import { ReviewNeeded, type Decision, type Pair } from './choice';

const version = 2;
export async function activate(server: TestServer, clients: { web: number; iphone: number }) {
  // Simulated deployment prerequisite. Runtime enforcement is separate:
  // even a previously offline client must never use the old write RPC.
  if (clients.web !== version || clients.iphone !== version) throw new Error('wait for both clients');
  await server.pg.exec(readFileSync(new URL('./protocol.sql', import.meta.url), 'utf8'));
}

export interface GoalRemote extends Remote<RecordKind> {
  space: string;
  account: string;
  decide(row: PushRow<RecordKind>, choice: Decision): Promise<RemoteRow<RecordKind>[]>;
  decideAll(rows: PushRow<RecordKind>[], choices: Decision[]): Promise<RemoteRow<RecordKind>[]>;
}

export function updatedClient(server: TestServer, account: string, space: string): GoalRemote {
  const original = server.remote(account, space);
  async function push(rows: PushRow<RecordKind>[], decision?: Decision | Decision[]) {
    const response = await asUser(server.pg, account, tx =>
      tx.query<RemoteRow<RecordKind> & { review: Pair | null }>(
        'select * from public.push_records($1, $2::jsonb, $3, $4::jsonb)',
        [space, JSON.stringify(rows), version, decision ? JSON.stringify(decision) : null]));
    const held = response.rows.find(r => r.review !== null);
    if (held?.review) {
      const { local, remote, rev } = held.review;
      const sent = rows.find(r => r.kind === 'setPlans' && r.id === held.id);
      if (decision || response.rows.length !== 1 || !sent || held.kind !== 'setPlans' ||
          !isDeepStrictEqual(JSON.parse(JSON.stringify(sent.data)), local) || remote.id !== held.id ||
          !isValidRecord('setPlans', remote) || !Number.isSafeInteger(rev) || rev <= 0) {
        throw new Error('invalid goal comparison');
      }
      throw new ReviewNeeded(held.review);
    }
    return response.rows.map(({ review: _, ...row }) => ({ ...row, rev: Number(row.rev), updated_at: Number(row.updated_at) }));
  }
  return { account, space, pull: original.pull, push, decide: (row, choice) => push([row], choice), decideAll: push };
}
