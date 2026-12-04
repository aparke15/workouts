import { randomUUID } from 'node:crypto';
import type { PGlite } from '@electric-sql/pglite';
import { ACCOUNT_KINDS, RECORD_KINDS, type AccountKind, type RecordKind } from '../db/db';
import type { BaseRecord, ID } from '../domain/types';
import type { AccountRemote, AccountRemoteRow, AccountRow } from './account';
import type { PushRow, Remote, RemoteRow } from './engine';
import { asUser, startServer } from './testServer';

/*
 * Test-only: the `Remote` and `AccountRemote` seams, in process, against the real schema
 * (testServer.ts). Each call runs as a signed-in member, the way PostgREST would, without HTTP.
 * Start one per test file; make fresh users and a fresh space per test.
 */

interface DbRow {
  kind: string;
  id: string;
  data: BaseRecord;
  updated_at: number | string | bigint;
  rev: number | string | bigint;
}

const toRow = <K extends string>(kinds: readonly K[]) =>
  (r: DbRow): (Omit<RemoteRow, 'kind'> & { kind: K }) | null =>
    (kinds as readonly string[]).includes(r.kind) ? { kind: r.kind as K, id: r.id, data: r.data, updated_at: Number(r.updated_at), rev: Number(r.rev) } : null;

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

  /** The space-records seam as `user`. */
  remote(user: ID): Remote {
    const pg = this.pg;
    return {
      async push(space, rows) {
        const r = await asUser(pg, user, (tx) => tx.query<DbRow>('select * from public.push_records($1, $2::jsonb)', [space, JSON.stringify(rows)]));
        return r.rows.map(toRemote).filter(present);
      },
      async pull(space, after, limit) {
        const r = await asUser(pg, user, (tx) =>
          tx.query<DbRow>('select kind, id, data, updated_at, rev from public.records where space_id = $1 and rev > $2 order by rev limit $3', [space, after, limit]),
        );
        return r.rows.map(toRemote).filter(present);
      },
    };
  }

  /** The account-records seam as `user`. */
  accountRemote(user: ID): AccountRemote {
    const pg = this.pg;
    return {
      async push(rows: AccountRow[]): Promise<AccountRemoteRow[]> {
        const r = await asUser(pg, user, (tx) => tx.query<DbRow>('select * from public.push_account_records($1::jsonb)', [JSON.stringify(rows)]));
        return r.rows.map(toAccount).filter(present);
      },
      async pull(after: number, limit: number): Promise<AccountRemoteRow[]> {
        const r = await asUser(pg, user, (tx) => tx.query<DbRow>('select kind, id, data, updated_at, rev from public.account_records where rev > $1 order by rev limit $2', [after, limit]));
        return r.rows.map(toAccount).filter(present);
      },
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

/** Wraps any `Remote` to steer a test: edit while a push is in flight, or force paged pulls. */
export class SteeredRemote implements Remote {
  /** Caps a pull page, to exercise paging. */
  pageSize = Infinity;
  /** Called at the start of each push, e.g. to simulate an edit while the request is in flight. */
  onPush?: (rows: PushRow[]) => Promise<void> | void;

  constructor(private readonly inner: Remote) {}

  async push(space: ID, rows: PushRow[]): Promise<RemoteRow[]> {
    await this.onPush?.(rows);
    return this.inner.push(space, rows);
  }

  pull(space: ID, after: number, limit: number): Promise<RemoteRow[]> {
    return this.inner.pull(space, after, Math.min(limit, this.pageSize));
  }
}
