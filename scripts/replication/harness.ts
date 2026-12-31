import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { LiftDB, withoutSyncMark } from '../../src/db/db';
import { ALL_KINDS, type Kind, type RecordSetName } from '../../src/domain/kinds';
import type { BaseRecord } from '../../src/domain/types';
import { accountRecordSet } from '../../src/sync/account';
import { spaceRecordSet } from '../../src/sync/engine';
import { replicate, type PushRow, type RecordSet, type Remote, type RemoteRow, type Replicated } from '../../src/sync/replicator';

export const DIR = resolve(import.meta.dirname, '../../fixtures/replication/v1');
export const manifest = JSON.parse(readFileSync(resolve(DIR, '../v1-manifest.json'), 'utf8')) as {
  version: number;
  source: string;
  steps: Record<string, number>;
};

export interface Write {
  kind: Kind;
  data: BaseRecord;
  clean?: true;
}

export type Request =
  | { rpc: 'push_account_records' | 'push_records'; rows: PushRow[] }
  | { table: 'account_records' | 'records'; after: number; limit: number; kinds: readonly Kind[] };

export interface Reply {
  beforeReply?: Write[];
  response: RemoteRow[] | 'offline';
}

export interface Input {
  label: string;
  set: RecordSetName;
  writes?: Write[];
  omitKind?: Kind;
  pullOnly?: true;
}

export interface Step extends Input {
  exchanges: ({ request: Request } & Reply)[];
  expected: {
    result: Replicated<Kind> | 'offline';
    rows: (Write & { dirty: boolean })[];
    settings: Record<string, unknown>;
  };
}

export interface Fixture {
  version: 1;
  source: string;
  serverTime: number;
  name: string;
  account: string;
  space: string;
  registry: Record<RecordSetName, readonly Kind[]>;
  steps: Step[];
}

export async function withPhone(name: string, run: (d: LiftDB) => Promise<void>) {
  const d = new LiftDB(`replication-${name}`);
  try {
    await run(d);
  } finally {
    await d.delete();
  }
}

async function write(d: LiftDB, writes: Write[] = []) {
  for (const { kind, data, clean } of writes) {
    // Dexie's dirty hook can mutate its input. Keep the transcript untouched.
    const put = () => d.recordTable(kind).put(structuredClone(data));
    if (clean) await d.syncWrite(put);
    else await put();
  }
}

export async function runStep(
  d: LiftDB,
  scope: Pick<Fixture, 'account' | 'space'>,
  input: Input,
  exchange: (request: Request) => Promise<Reply>,
): Promise<Step['expected']> {
  await write(d, input.writes);
  const account = input.set === 'account';
  const set: RecordSet<Kind> = account ? accountRecordSet(scope.account) : spaceRecordSet(scope.space);
  if (input.omitKind) set.kinds = set.kinds.filter((k) => k !== input.omitKind);

  const offline = new Error('offline');
  const send = async (request: Request) => {
    const { beforeReply, response } = await exchange(request);
    if (beforeReply) await write(d, beforeReply);
    if (response === 'offline') throw offline;
    return structuredClone(response);
  };
  const remote: Remote = {
    push: (rows) => send({ rpc: account ? 'push_account_records' : 'push_records', rows }),
    pull: (after, limit, kinds) => send({ table: account ? 'account_records' : 'records', after, limit, kinds }),
  };

  let result: Step['expected']['result'];
  try {
    const { changed, ...counts } = await replicate(d, set, remote, { pullOnly: input.pullOnly });
    // The transcripts record what changed, not each row's version before it.
    result = { ...counts, changed: changed.map(({ kind, data }) => ({ kind, data })) };
  } catch (e) {
    if (e !== offline) throw e;
    result = 'offline';
  }

  // Pull prefetches its next page before committing this one. Even on a dropped
  // request, wait for replicate to settle before reading the committed cursor.
  const rows: Step['expected']['rows'] = [];
  for (const kind of ALL_KINDS) {
    for (const row of await d.recordTable(kind).toArray()) rows.push({ kind, data: withoutSyncMark(row), dirty: row.dirty === 1 });
  }
  const settings = Object.fromEntries((await d.settings.toArray()).map(({ key, value }) => [key, JSON.parse(value)]));
  return { result, rows, settings };
}
