import { randomUUID } from 'node:crypto';
import type { PGlite } from '@electric-sql/pglite';
import { ACCOUNT_KINDS, RECORD_KINDS, type AccountKind, type LiftDB, type RecordKind } from '../db/db';
import type { BaseRecord, ID } from '../domain/types';
import type { PushRow, Remote, RemoteRow, SyncKind } from './replicator';
import { asAccountType, toSpace, type SpaceRow, type SpaceServer } from './spaceServer';
import { asUser, startServer } from './testServer';
import type { TrainerServer } from './trainerView';

/*
 * Test-only: the `Remote` seams (space and account records), the `SpaceServer` seam and the `TrainerServer` seam, in process, against the real schema
 * (testServer.ts). Each call runs as a signed-in member, the way PostgREST would, without HTTP.
 * Start one per test file; make fresh users and a fresh space per test.
 */

interface DbRow {
  kind: string;
  id: string;
  data: BaseRecord;
  updated_at: number | string | bigint;
  rev: number | string | bigint | null;
  refused?: string | null;
}

const toRow = <K extends SyncKind>(kinds: readonly K[]) =>
  (r: DbRow): RemoteRow<K> | null =>
    (kinds as readonly string[]).includes(r.kind) ? { kind: r.kind as K, id: r.id, data: r.data, updated_at: Number(r.updated_at), rev: Number(r.rev), ...(r.refused ? { refused: r.refused } : {}) } : null;

const toRemote = toRow<RecordKind>(RECORD_KINDS);
const toAccount = toRow<AccountKind>(ACCOUNT_KINDS);
const present = <T>(r: T | null): r is T => r !== null;

export class TestServer {
  private constructor(readonly pg: PGlite) {}

  static async start(): Promise<TestServer> {
    return new TestServer(await startServer());
  }

  /** A new account. */
  async newUser(type?: 'trainer' | 'individual'): Promise<ID> {
    const id = randomUUID();
    await this.pg.query('insert into auth.users (id, email) values ($1, $2)', [id, `${id}@example.test`]);
    if (type) await asUser(this.pg, id, (tx) => tx.query('select public.set_account_type($1)', [type]));
    return id;
  }

  /** A new trainer with a new client space, and its invite code. */
  async newSpace(): Promise<{ space: ID; trainer: ID; inviteCode: string }> {
    const trainer = await this.newUser('trainer');
    const r = await asUser(this.pg, trainer, (tx) => tx.query<{ id: string; invite_code: string }>(`select * from public.create_space('test space')`));
    return { space: r.rows[0]!.id, trainer, inviteCode: r.rows[0]!.invite_code };
  }

  /** A new account that joins with `inviteCode` as the space's client. */
  async newClient(inviteCode: string): Promise<ID> {
    const client = await this.newUser('individual');
    const r = await asUser(this.pg, client, (tx) => tx.query('select * from public.join_space($1)', [inviteCode]));
    if (!r.rows.length) throw new Error('could not join');
    return client;
  }

  /** One space's records, as `user`. */
  remote(user: ID, space: ID): Remote<RecordKind> {
    const pg = this.pg;
    return {
      async push(rows) {
        const r = await asUser(pg, user, (tx) => tx.query<DbRow>('select * from public.push_records($1, $2::jsonb)', [space, JSON.stringify(rows)]));
        return r.rows.map(toRemote).filter(present);
      },
      async pull(after, limit, kinds) {
        const r = await asUser(pg, user, (tx) =>
          tx.query<DbRow>('select kind, id, data, updated_at, rev from public.records where space_id = $1 and rev > $2 and kind = any($4) order by rev limit $3', [
            space,
            after,
            limit,
            kinds,
          ]),
        );
        return r.rows.map(toRemote).filter(present);
      },
    };
  }

  /** `user`'s account records. */
  accountRemote(user: ID): Remote<AccountKind> {
    const pg = this.pg;
    return {
      async push(rows) {
        const r = await asUser(pg, user, (tx) => tx.query<DbRow>('select * from public.push_account_records($1::jsonb)', [JSON.stringify(rows)]));
        return r.rows.map(toAccount).filter(present);
      },
      async pull(after, limit, kinds) {
        const r = await asUser(pg, user, (tx) =>
          tx.query<DbRow>('select kind, id, data, updated_at, rev from public.account_records where rev > $1 and kind = any($3) order by rev limit $2', [after, limit, kinds]),
        );
        return r.rows.map(toAccount).filter(present);
      },
    };
  }

  /** The space lifecycle's seam, as `user`. */
  spaces(user: ID): SpaceServer {
    const pg = this.pg;
    const call = async (sql: string, params: unknown[] = []) => (await asUser(pg, user, (tx) => tx.query<SpaceRow>(sql, params))).rows.map(toSpace);
    const one = async (sql: string, params: unknown[], none: string) => {
      const [s] = await call(sql, params);
      if (!s) throw new Error(none);
      return s;
    };
    const run = async (sql: string, params: unknown[]) => {
      await asUser(pg, user, (tx) => tx.query(sql, params));
    };
    const scalar = async (sql: string, params: unknown[] = []) => asAccountType((await asUser(pg, user, (tx) => tx.query<{ t: unknown }>(sql, params))).rows[0]?.t);
    return {
      mySpaces: () => call('select * from public.my_spaces()'),
      createSpace: (name, personal = false) => one('select * from public.create_space($1, $2)', [name, personal], 'no space'),
      joinSpace: (code) => one('select * from public.join_space($1)', [code], 'no trainer with that code'),
      newInviteCode: (space) => one('select * from public.new_invite_code($1)', [space], 'that space is gone'),
      removeClient: (space) => one('select * from public.remove_client($1)', [space], 'that space is gone'),
      departSpace: async (d) =>
        (await asUser(pg, user, (tx) => tx.query<{ accepted: boolean }>('select * from public.depart_space($1, $2, $3, $4)', [d.operation, d.action, d.space, d.membership]))).rows[0]!.accepted,
      leaveSpace: (space) => run('select public.leave_space($1)', [space]),
      deleteSpace: (space) => run('select public.delete_space($1)', [space]),
      myAccountType: () => scalar('select public.my_account_type() as t'),
      setAccountType: (type) => scalar('select public.set_account_type($1) as t', [type]),
    };
  }

  /** The trainer view's seam, as `user`. */
  trainer(user: ID): TrainerServer {
    const pg = this.pg;
    const rows = async <R>(sql: string, params: unknown[]) => (await asUser(pg, user, (tx) => tx.query<R>(sql, params))).rows;
    return {
      async spaceRecords(space, kinds, since) {
        const r = await rows<DbRow>(
          'select kind, id, data, updated_at, rev from public.records where space_id = $1 and kind = any($2) and ($3::bigint is null or updated_at > $3) limit 5000',
          [space, kinds, since ?? null],
        );
        return r.map(toRemote).filter(present);
      },
      sharedBodyEntries: (space) => rows<{ id: string; data: unknown }>('select id, data from public.shared_body_entries($1)', [space]),
      sharedCheckIns: (since) => rows<{ space_id: ID; id: string | null; data: unknown }>('select space_id, id, data from public.shared_check_ins($1)', [since]),
    };
  }

  /**
   * Test setup only, not part of the seam: writes a row into `records` as the database owner,
   * past every check push_records makes (e.g. a record the server would refuse).
   */
  async ownerWrite(space: ID, row: { kind: string; id: string; data: unknown; updated_at: number }): Promise<void> {
    await this.pg.query(
      `insert into public.records (space_id, kind, id, data, updated_at, rev) values ($1, $2, $3, $4::jsonb, $5, nextval('public.records_rev'))
       on conflict (space_id, kind, id) do update set data = excluded.data, updated_at = excluded.updated_at, rev = excluded.rev`,
      [space, row.kind, row.id, JSON.stringify(row.data), row.updated_at],
    );
  }

  /** Test setup only: the same, into one account's `account_records`. */
  async ownerWriteAccount(user: ID, row: { kind: string; id: string; data: unknown; updated_at: number }): Promise<void> {
    await this.pg.query(
      `insert into public.account_records (user_id, kind, id, data, updated_at, rev) values ($1, $2, $3, $4::jsonb, $5, nextval('public.records_rev'))
       on conflict (user_id, kind, id) do update set data = excluded.data, updated_at = excluded.updated_at, rev = excluded.rev`,
      [user, row.kind, row.id, JSON.stringify(row.data), row.updated_at],
    );
  }
}

/**
 * Resolves once a pull cursor on `d` stands at exactly `rev` for exactly `kinds`: the page that
 * ended there is stored. A pull asks for its next page before it writes this one, so the request
 * alone doesn't say that the page before it is in. (`>=` would also match an older cursor that a
 * catch-up is pulling below, before the page is in.)
 */
export async function pageStored(d: LiftDB, rev: number, kinds: readonly string[]): Promise<void> {
  const want = [...kinds].sort().join();
  const reached = (value: string) => {
    try {
      const c = JSON.parse(value) as { rev?: unknown; kinds?: unknown };
      return Number(c.rev) === rev && Array.isArray(c.kinds) && [...(c.kinds as string[])].sort().join() === want;
    } catch {
      return false;
    }
  };
  while (!(await d.settings.where('key').startsWith('sync.cursor:').toArray()).some((s) => reached(s.value))) await new Promise((r) => setTimeout(r, 2));
}

/** Wraps any `Remote` to steer a test: edit while a push is in flight, or force paged pulls. */
export class SteeredRemote<K extends SyncKind = SyncKind> implements Remote<K> {
  /** Caps a pull page, to exercise paging. */
  pageSize = Infinity;
  /** Called at the start of each push, e.g. to simulate an edit while the request is in flight. */
  onPush?: (rows: PushRow<K>[]) => Promise<void> | void;
  /** Called with each page before it's handed over, e.g. to simulate an edit while the request is in flight. */
  onPull?: (rows: RemoteRow<K>[]) => Promise<void> | void;
  /** Every row pulls have returned. */
  readonly pulled: RemoteRow<K>[] = [];

  constructor(private readonly inner: Remote<K>) {}

  async push(rows: PushRow<K>[]): Promise<RemoteRow<K>[]> {
    await this.onPush?.(rows);
    return this.inner.push(rows);
  }

  async pull(after: number, limit: number, kinds: readonly K[]): Promise<RemoteRow<K>[]> {
    const rows = await this.inner.pull(after, Math.min(limit, this.pageSize), kinds);
    this.pulled.push(...rows);
    await this.onPull?.(rows);
    return rows;
  }
}

/**
 * Wraps a real `TrainerServer` (not a fake: ADR-0001) and makes the chosen calls throw, to test
 * how the trainer view copes with a failed read.
 */
export class FailingTrainerServer implements TrainerServer {
  /** Spaces whose `spaceRecords` throws. */
  readonly spaceRecordsFails = new Set<ID>();
  /** `sharedCheckIns` throws. */
  sharedCheckInsFails = false;

  constructor(private readonly inner: TrainerServer) {}

  spaceRecords(space: ID, kinds: RecordKind[], since?: number): Promise<RemoteRow<RecordKind>[]> {
    if (this.spaceRecordsFails.has(space)) return Promise.reject(new Error(`could not read ${space}`));
    return this.inner.spaceRecords(space, kinds, since);
  }

  sharedBodyEntries(space: ID): Promise<{ id: string; data: unknown }[]> {
    return this.inner.sharedBodyEntries(space);
  }

  sharedCheckIns(since: string): Promise<{ space_id: ID; id: string | null; data: unknown }[]> {
    if (this.sharedCheckInsFails) return Promise.reject(new Error('could not read check-ins'));
    return this.inner.sharedCheckIns(since);
  }
}
