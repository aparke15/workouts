import { ACCOUNT_KINDS, RECORD_KINDS, SpaceLoadingError, TABLES, withoutSyncMark, type AccountKind, type LiftDB, type RecordKind } from '../db/db';
import { PHONE_SPACE, buildBackup, rowCount, clientTraining, overlay, type Backup, type BackupSpaceInfo, type KindRows } from '../domain/backup';
import type { BaseRecord, ID } from '../domain/types';
import { isValidAccountRecord, isValidRecord } from '../domain/validate';
import { refusedRecords, type Remote, type SyncKind } from './replicator';
import type { SpaceInfo } from './status';

/*
 * Making a backup (docs/specs/phase-24-data-safety.md): from the server when signed in and
 * online, every space this account is in, with this phone's unpushed changes laid over the
 * space it shows; or from this phone alone (no sync, signed out, or offline). Reads only what
 * row-level security already lets the account read, through the same pull as sync.
 */

export interface BackupProgress {
  /** 1-based: the space being read now (spaces + 1 while reading the account's own records). */
  space: number;
  spaces: number;
  /** Rows read so far. */
  records: number;
}

export interface SnapshotOptions {
  onProgress?: (p: BackupProgress) => void;
  signal?: AbortSignal;
}

interface PhoneRows<K extends SyncKind> {
  rows: KindRows<K>;
  pending: Set<string>;
}

/** Everything of these kinds on this phone, deleted rows and deletion markers included, and which rows haven't reached the server. */
export async function phoneRows<K extends SyncKind>(d: LiftDB, kinds: readonly K[]): Promise<PhoneRows<K>> {
  const rows: KindRows<K> = {};
  const pending = new Set<string>();
  // Refused records are kept only here: they count as not on the server.
  for (const r of await refusedRecords(d)) pending.add(`${r.kind}:${r.id}`);
  await d.transaction('r', [...kinds], async () => {
    for (const k of kinds) {
      rows[k] = (await d.recordTable(k).toArray()).map((r) => {
        if (r.dirty === 1) pending.add(`${k}:${r.id}`);
        return withoutSyncMark(r);
      });
    }
  });
  return { rows, pending };
}

const PAGE = 1000;

function stopIfAborted(signal?: AbortSignal): void {
  if (signal?.aborted) throw new DOMException('backup cancelled', 'AbortError');
}

/** Every row of `kinds` the remote holds, by rev, in pages; rows that fail `isValid` are dropped (as a pull would). */
async function pullAll<K extends SyncKind>(remote: Remote<K>, kinds: readonly K[], isValid: (k: K, d: unknown) => boolean, onRows: (n: number) => void, signal?: AbortSignal): Promise<KindRows<K>> {
  // By id: a row changed between two pages gets a newer rev and comes again. A file with both is refused on restore.
  const rows = new Map(kinds.map((k) => [k, new Map<ID, BaseRecord>()]));
  let after = 0;
  for (;;) {
    stopIfAborted(signal);
    const page = await remote.pull(after, PAGE, kinds);
    if (!page.length) break;
    for (const r of page) {
      after = Math.max(after, r.rev);
      const d = r.data as { id?: unknown } | null;
      const byId = rows.get(r.kind);
      if (!byId || !d || d.id !== r.id || !isValid(r.kind, d)) continue;
      byId.set(r.id, r.data);
    }
    onRows(page.length);
  }
  const out: KindRows<K> = {};
  for (const [k, byId] of rows) out[k] = [...byId.values()];
  return out;
}

const info = (s: SpaceInfo): BackupSpaceInfo => ({ id: s.id, name: s.name, role: s.role, personal: s.personal });

/** Personal first, then client spaces the account trains, then trainers' spaces it's a client in. */
const rank = (s: SpaceInfo) => (s.personal ? 0 : s.role === 'trainer' ? 1 : 2);

/** A section's rows: a client space holds only the client's own training. */
const section = (s: BackupSpaceInfo, rows: KindRows<RecordKind>) => ({ info: s, rows: s.role === 'client' ? clientTraining(rows) : rows });

const PARTIAL = "this space is still loading, so a backup from this phone would miss some of it. try again once it's all here.";

/** A backup from the server: every space in `spaces` and the account's records, with this phone's unpushed changes laid over the shown space and the account. */
export async function serverSnapshot(
  d: LiftDB,
  src: { spaces: SpaceInfo[]; shown?: SpaceInfo; remote: (space: ID) => Remote<RecordKind>; account: Remote<AccountKind> },
  opts: SnapshotOptions = {},
): Promise<Backup> {
  const spaces = [...src.spaces].sort((a, b) => rank(a) - rank(b) || a.name.localeCompare(b.name));
  // Read before the first request and again after the server's rows. An edit that reaches the
  // server after its last page was read isn't waiting any more, so only the first reading has it.
  const [space, own] = [await phoneRows(d, RECORD_KINDS), await phoneRows(d, ACCOUNT_KINDS)];
  const over = <K extends SyncKind>(server: KindRows<K>, before: PhoneRows<K>, after: PhoneRows<K>) =>
    overlay(overlay(server, before.rows, before.pending), after.rows, after.pending);
  let records = 0;
  const progress = (space: number) => (n: number) => {
    records += n;
    opts.onProgress?.({ space, spaces: spaces.length, records });
  };
  const sections = [];
  for (const [i, s] of spaces.entries()) {
    opts.onProgress?.({ space: i + 1, spaces: spaces.length, records });
    let rows = await pullAll(src.remote(s.id), RECORD_KINDS, isValidRecord, progress(i + 1), opts.signal);
    if (s.id === src.shown?.id) rows = over(rows, space, await phoneRows(d, RECORD_KINDS));
    sections.push(section(info(s), rows));
  }
  // Not in a space the server listed (not entered one yet, or just removed from it): what's here still goes in.
  if (!spaces.some((s) => s.id === src.shown?.id)) {
    if (await d.loadingNow()) throw new SpaceLoadingError(PARTIAL);
    const mine = await phoneRows(d, RECORD_KINDS);
    if (rowCount(mine.rows) > 0) sections.push(section(src.shown ? info(src.shown) : PHONE_SPACE, mine.rows));
  }
  opts.onProgress?.({ space: spaces.length + 1, spaces: spaces.length, records });
  const theirs = await pullAll(src.account, ACCOUNT_KINDS, isValidAccountRecord, progress(spaces.length + 1), opts.signal);
  const account = over(theirs, own, await phoneRows(d, ACCOUNT_KINDS));
  stopIfAborted(opts.signal);
  return buildBackup({ source: 'server', at: Date.now(), spaces: sections, account });
}

/**
 * A backup from this phone alone: the space it shows (or, without sync, its only one) and the
 * account's records. Not while the space is still loading: it would hold only part of it.
 */
export async function phoneSnapshot(d: LiftDB, shown?: SpaceInfo): Promise<Backup> {
  // In one transaction, so a load can't start between the check and the reading.
  const [space, account] = await d.transaction('r', [...TABLES], async () => {
    if (await d.loadingNow()) throw new SpaceLoadingError(PARTIAL);
    return [await phoneRows(d, RECORD_KINDS), await phoneRows(d, ACCOUNT_KINDS)] as const;
  });
  return buildBackup({ source: 'phone', at: Date.now(), spaces: [section(shown ? info(shown) : PHONE_SPACE, space.rows)], account: account.rows });
}
