import { ACCOUNT_KINDS, RECORD_KINDS, SpaceLoadingError, TABLES, withoutSyncMark, type AccountKind, type LiftDB, type RecordKind } from '../db/db';
import { PHONE_SPACE, buildBackup, rowCount, clientTraining, overlay, type Backup, type BackupSpaceInfo, type KindRows } from '../domain/backup';
import type { BaseRecord, ID } from '../domain/types';
import { isValidAccountRecord, isValidRecord } from '../domain/validate';
import { refusedRecords, type Remote, type SyncKind } from './replicator';
import { accountOwner, storedSpace } from './spaceLifecycle';
import { AccountChanged } from './spaceList';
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

/** Everything of these kinds on this phone, deleted rows and deletion markers included, and which rows haven't reached the server. */
export async function phoneRows<K extends SyncKind>(d: LiftDB, kinds: readonly K[]): Promise<{ rows: KindRows<K>; pending: Set<string> }> {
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

/**
 * What this phone holds and the space it's from, read at once: another tab can switch spaces or
 * sign out at any moment, and no record may end up under another space's name. Throws if it's all
 * still another account's: a session can end without a sign-out here, and what's here only goes
 * with the next account's first sync (claimAccount).
 */
const phoneCopy = (d: LiftDB, user?: ID) =>
  d.transaction('r', [...TABLES], async () => {
    if (user && ((await accountOwner(d, user)) ?? user) !== user) throw new AccountChanged();
    return {
      shown: await storedSpace(d),
      loading: await d.loadingNow(),
      space: await phoneRows(d, RECORD_KINDS),
      account: await phoneRows(d, ACCOUNT_KINDS),
    };
  });

const PAGE = 1000;

function stopIfAborted(signal?: AbortSignal): void {
  if (signal?.aborted) throw new DOMException('backup cancelled', 'AbortError');
}

/** Every row of `kinds` the remote holds, by rev, in pages; rows that fail `isValid` are dropped (as a pull would). `check` throws to stop before a page. */
async function pullAll<K extends SyncKind>(remote: Remote<K>, kinds: readonly K[], isValid: (k: K, d: unknown) => boolean, onRows: (n: number) => void, check: () => void): Promise<KindRows<K>> {
  // By id: a row changed between two pages gets a newer rev and comes again. A file with both is refused on restore.
  const rows = new Map(kinds.map((k) => [k, new Map<ID, BaseRecord>()]));
  let after = 0;
  for (;;) {
    check();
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

/** The section for what's on the phone (without sync, or before it's in a space, that's just "this phone"). */
const phoneSection = ({ shown, space }: Awaited<ReturnType<typeof phoneCopy>>) => section(shown ? info(shown) : PHONE_SPACE, space.rows);

const PARTIAL = "this space is still loading, so a backup from this phone would miss some of it. try again once it's all here.";

/** The account lost a space while its backup was being made, so the file could miss some of it. */
export class SpacesChanged extends Error {
  constructor() {
    super('your spaces changed while it was being made. try again.');
  }
}

/**
 * A backup from the server: every space `spaces` lists and the account's records, with the
 * changes this phone hadn't pushed when it started laid over the shown space and the account.
 * `user` is whose it is. `checkAccount` throws once someone else is signed in: requests go out as
 * whoever is.
 */
export async function serverSnapshot(
  d: LiftDB,
  src: { user?: ID; spaces: () => Promise<SpaceInfo[]>; remote: (space: ID) => Remote<RecordKind>; account: Remote<AccountKind>; checkAccount?: () => void },
  opts: SnapshotOptions = {},
): Promise<Backup> {
  // Before the server: a change that goes up meanwhile is then in one or the other.
  const phone = await phoneCopy(d, src.user);
  const check = () => {
    stopIfAborted(opts.signal);
    src.checkAccount?.();
  };
  const spaces = [...(await src.spaces())].sort((a, b) => rank(a) - rank(b) || a.name.localeCompare(b.name));
  let records = 0;
  const progress = (space: number) => (n: number) => {
    records += n;
    opts.onProgress?.({ space, spaces: spaces.length, records });
  };
  const sections = [];
  for (const [i, s] of spaces.entries()) {
    opts.onProgress?.({ space: i + 1, spaces: spaces.length, records });
    let rows = await pullAll(src.remote(s.id), RECORD_KINDS, isValidRecord, progress(i + 1), check);
    if (s.id === phone.shown?.id) rows = overlay(rows, phone.space.rows, phone.space.pending);
    sections.push(section(info(s), rows));
  }
  // Not in a space the server listed (not entered one yet, or just removed from it): what's here still goes in.
  if (!spaces.some((s) => s.id === phone.shown?.id)) {
    if (phone.loading) throw new SpaceLoadingError(PARTIAL);
    if (rowCount(phone.space.rows) > 0) sections.push(phoneSection(phone));
  }
  opts.onProgress?.({ space: spaces.length + 1, spaces: spaces.length, records });
  const account = overlay(await pullAll(src.account, ACCOUNT_KINDS, isValidAccountRecord, progress(spaces.length + 1), check), phone.account.rows, phone.account.pending);
  // The server answers for a space the account was just removed from with no rows, not an error.
  const now = await src.spaces();
  check();
  if (!spaces.every((s) => now.some((n) => n.id === s.id && n.role === s.role))) throw new SpacesChanged();
  return buildBackup({ source: 'server', at: Date.now(), spaces: sections, account });
}

/**
 * A backup from this phone alone: the space it shows (or, without sync, its only one) and the
 * account's records. Not while the space is still loading: it would hold only part of it.
 */
export async function phoneSnapshot(d: LiftDB): Promise<Backup> {
  const phone = await phoneCopy(d);
  if (phone.loading) throw new SpaceLoadingError(PARTIAL);
  return buildBackup({ source: 'phone', at: Date.now(), spaces: [phoneSection(phone)], account: phone.account.rows });
}
