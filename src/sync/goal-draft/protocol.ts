// One decoder for the disposable PostgreSQL and PostgREST transports.
// No choice or account data is ever included in a thrown message.
import { RECORD_KINDS, type RecordKind } from '../../db/db';
import type { Program, Day, Exercise } from '../../domain/types';
import { isValidRecord } from '../../domain/validate';
import { same, type RemoteRow, type Remote, type PushRow } from '../replicator';
import { combine, version, type Binding, type Decision, type Pair, type Plan } from './choice';
import { webProtocol } from './version';

export class UpdateRequired extends Error {
  constructor() {
    super('sync paused. update Workout Guy before syncing again. your unsent changes are saved on this device.');
  }
}

export class ReviewChanged extends Error {
  constructor() { super('review changed'); }
}

export interface Context {
  plan: Plan;
  rev: number;
  exercise: Exercise | null;
  program: Program | null;
  day: Day | null;
  binding: Binding;
}

export interface GoalRemote extends Remote<RecordKind> {
  space: string;
  account: string;
  checkAccount(): void;
  compatible(): Promise<void>;
  context(id: string): Promise<Context>;
  decide(row: PushRow<RecordKind>, choice: Decision): Promise<RemoteRow<RecordKind>[]>;
  decideAll(rows: PushRow<RecordKind>[], choices: Decision[]): Promise<RemoteRow<RecordKind>[]>;
}

export type Call = (name: 'goal_protocol' | 'goal_context' | 'pull_goal_records' | 'push_records',
  args: Record<string, unknown>) => Promise<unknown>;

type Wire = RemoteRow<RecordKind> & { review?: Pair | null };

export async function requireCompatible(call: Call, current = webProtocol) {
  let contract: unknown;
  try {
    contract = await call('goal_protocol', {});
  } catch (error) {
    const code = (error as { code?: unknown } | null)?.code;
    if (code === 'PGRST202' || code === '42883' || code === 'P1100') throw new UpdateRequired();
    throw error;
  }
  if (current !== webProtocol || !same(contract, { server: current, web: current, iphone: current })) {
    throw new UpdateRequired();
  }
}

function decode(data: unknown, sent?: PushRow<RecordKind>[], answering = false) {
  if (!Array.isArray(data)) throw new Error('invalid goal sync response');
  return (data as Wire[]).map(row => {
    const pair = row.review;
    if (pair != null) {
      const submitted = sent?.find(r => r.kind === 'setPlans' && r.id === row.id);
      if (answering || data.length !== 1 || row.kind !== 'setPlans' || !submitted ||
          !same(submitted.data, pair.local) || !isValidRecord('setPlans', pair.remote) ||
          !Number.isSafeInteger(pair.rev) || pair.rev <= 0 || row.refused || row.data != null) {
        throw new Error('invalid goal comparison');
      }
      // Only a real, same-slot conflict may interrupt a batch as review.
      combine(pair, false);
      throw new Error('unexpected goal comparison');
    }
    const { kind, id, data: record } = row;
    const rev = Number(row.rev), updated_at = Number(row.updated_at);
    if (!RECORD_KINDS.includes(kind) || !Number.isSafeInteger(rev) || rev < (row.refused ? 0 : 1) ||
        !Number.isFinite(updated_at) || !record || record.id !== id || (row.refused && !sent)) {
      throw new Error('invalid goal sync response');
    }
    if (kind === 'setPlans' && !row.refused) version(record as Plan);
    return { kind, id, data: record, updated_at, rev, ...(row.refused && { refused: row.refused }) };
  });
}

export function goalRemote(account: string, space: string, rpc: Call, checkAccount: () => void,
                           protocol = webProtocol): GoalRemote {
  const call: Call = async (name, args) => {
    checkAccount();
    try {
      const response = await rpc(name, args);
      checkAccount();
      return response;
    } catch (err) {
      const code = (err as { code?: unknown } | null)?.code;
      if (code === 'P1100' || code === 'PGRST202' || code === '42883') throw new UpdateRequired();
      if (code === 'P1112') throw new ReviewChanged();
      throw err;
    }
  };
  const scope = { p_space: space, p_version: protocol };
  async function push(rows: PushRow<RecordKind>[], decision?: Decision | Decision[]) {
    const data = await call('push_records', { ...scope, p_rows: rows, ...(decision && { p_review: decision }) });
    return decode(data, rows, !!decision);
  }
  return {
    account, space, checkAccount, compatible: () => requireCompatible(call, protocol),
    async context(id) {
      const result = await call('goal_context', { ...scope, p_id: id }) as Context | null;
      if (!result || !Number.isSafeInteger(result.rev) || result.rev <= 0 ||
          !isValidRecord('setPlans', result.plan) || result.plan.id !== id ||
          !['trainer', 'client'].includes(result.binding?.role)) throw new ReviewChanged();
      return result;
    },
    async pull(after, limit, kinds) {
      const data = await call('pull_goal_records', { ...scope, p_after: after, p_limit: limit, p_kinds: kinds });
      return decode(data);
    },
    push, decide: (row, choice) => push([row], choice), decideAll: push,
  };
}
