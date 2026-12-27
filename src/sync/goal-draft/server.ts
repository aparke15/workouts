// In-process test transport only. Never imported by the site or a migration.
import { readFileSync } from 'node:fs';
import type { RecordKind } from '../../db/db';
import type { RemoteRow, Remote, PushRow } from '../replicator';
import type { TestServer } from '../testRemote';
import { asUser } from '../testServer';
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
}

export function updatedClient(server: TestServer, account: string, space: string): GoalRemote {
  const original = server.remote(account, space);
  async function push(rows: PushRow<RecordKind>[], decision?: Decision) {
    try {
      const response = await asUser(server.pg, account, tx =>
        tx.query<RemoteRow<RecordKind>>('select * from public.push_records($1, $2::jsonb, $3, $4::jsonb)',
          [space, JSON.stringify(rows), version, decision ? JSON.stringify(decision) : null]));
      return response.rows.map(row => ({ ...row, rev: Number(row.rev), updated_at: Number(row.updated_at) }));
    } catch (error) {
      const e = error as { code?: string; detail?: string };
      if (e.code === 'P1111' && e.detail) throw new ReviewNeeded(JSON.parse(e.detail) as Pair);
      throw error;
    }
  }
  return { account, space, pull: original.pull, push, decide: (row, choice) => push([row], choice) };
}
