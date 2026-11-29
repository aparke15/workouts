import type { ID } from '../domain/types';
import type { PushRow, Remote, RemoteRow } from './engine';

/**
 * In-memory stand-in for the Supabase `records` table and `push_records`, with the same rules:
 * newer updatedAt wins, ties go to the larger serialized value, every accepted write gets a new rev.
 * (The real SQL is tested in schema.test.ts.)
 */
export class FakeRemote implements Remote {
  rows = new Map<string, RemoteRow & { space: ID }>();
  rev = 0;
  /** Caps a pull page, to exercise paging. */
  pageSize = Infinity;
  /** Called at the start of each push, e.g. to simulate an edit while the request is in flight. */
  onPush?: (rows: PushRow[]) => Promise<void> | void;

  private key = (space: ID, r: { kind: string; id: ID }) => `${space}/${r.kind}/${r.id}`;

  async push(space: ID, rows: PushRow[]): Promise<RemoteRow[]> {
    await this.onPush?.(rows);
    const lost: RemoteRow[] = [];
    for (const r of rows) {
      const k = this.key(space, r);
      const cur = this.rows.get(k);
      const data = JSON.parse(JSON.stringify(r.data)) as RemoteRow['data'];
      const wins = !cur || cur.updated_at < r.updated_at || (cur.updated_at === r.updated_at && JSON.stringify(cur.data) < JSON.stringify(data));
      if (wins) this.rows.set(k, { ...r, data, rev: ++this.rev, space });
      else if (cur.updated_at !== r.updated_at || JSON.stringify(cur.data) !== JSON.stringify(data)) lost.push(strip(cur));
    }
    return lost;
  }

  async pull(space: ID, after: number, limit: number): Promise<RemoteRow[]> {
    return [...this.rows.values()]
      .filter((r) => r.space === space && r.rev > after)
      .sort((a, b) => a.rev - b.rev)
      .slice(0, Math.min(limit, this.pageSize))
      .map(strip);
  }
}

function strip(r: RemoteRow & { space?: ID }): RemoteRow {
  const { space: _space, ...rest } = r;
  return JSON.parse(JSON.stringify(rest)) as RemoteRow;
}
