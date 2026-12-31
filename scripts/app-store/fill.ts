/*
 * Fills the App Review demo accounts with the made-up training in demo-data.ts, through the same
 * calls the app makes. A second run brings dates up to today and undoes whatever a reviewer
 * changed in those spaces. It never touches an account that holds anything else.
 */
import type { BaseRecord } from '../../src/domain/types';
import { buildDemo, type DemoSpace } from './demo-data';

export interface StoredRow {
  kind: string;
  id: string;
  data: BaseRecord;
  updated_at: number | string;
}

/** One signed-in demo account. fill-demo.ts has the supabase-js one, the test an in-memory one. */
export interface DemoAccount {
  rpc(name: string, args?: Record<string, unknown>): Promise<unknown>;
  /** Every record in a space, or the account's own records without one. */
  read(space?: string): Promise<StoredRow[]>;
}

interface SpaceInfo {
  id: string;
  name: string;
  invite_code: string | null;
  invite_expires_at: string | null;
  personal: boolean;
  role: string;
  members: number;
}

/** What only the client may, or should, write in a trainer's space: their training. */
const CLIENT_KINDS = new Set(['setLogs', 'workouts', 'exerciseNotes']);
const MARKER = 'demo-own-upper-lower';
const BATCH = 400;

const spacesOf = async (a: DemoAccount) => ((await a.rpc('my_spaces')) ?? []) as SpaceInfo[];

/** The record without its clock, keys in order: Postgres stores jsonb keys in its own. */
function content(row: BaseRecord): string {
  const sorted = (v: unknown): unknown =>
    Array.isArray(v) ? v.map(sorted) : v && typeof v === 'object' ? Object.fromEntries(Object.entries(v).sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, x]) => [k, sorted(x)])) : v;
  return JSON.stringify(sorted({ ...row, updatedAt: 0 }));
}

type Row = { kind: string; data: BaseRecord };

/** The rows to send so the server holds `want` and nothing else. The newest write wins, so a changed row needs a later clock. */
function changes(want: Row[], have: StoredRow[], now: number): Row[] {
  const stored = new Map(have.map((r) => [`${r.kind}:${r.id}`, r]));
  const out: Row[] = [];
  for (const row of want) {
    const old = stored.get(`${row.kind}:${row.data.id}`);
    stored.delete(`${row.kind}:${row.data.id}`);
    if (old && content(old.data) === content(row.data)) continue;
    out.push(old ? { kind: row.kind, data: { ...row.data, updatedAt: Math.max(now, Number(old.updated_at) + 1) } } : row);
  }
  for (const old of stored.values()) {
    if (old.data.deletedAt !== undefined) continue;
    const at = Math.max(now, Number(old.updated_at) + 1);
    out.push({ kind: old.kind, data: { ...old.data, updatedAt: at, deletedAt: at } });
  }
  return out;
}

async function push(account: DemoAccount, rows: Row[], space?: string): Promise<number> {
  for (let i = 0; i < rows.length; i += BATCH) {
    const sent = rows.slice(i, i + BATCH).map(({ kind, data }) => ({ kind, id: data.id, data, updated_at: data.updatedAt }));
    const back = (await account.rpc(space ? 'push_records' : 'push_account_records', { ...(space ? { p_space: space } : {}), p_rows: sent })) as { kind: string; id: string; refused: string | null }[] | null;
    // The server answers only with rows it refused or kept its own copy of.
    if (back?.length) throw new Error(`the server didn't take ${back.length} rows, first ${back[0]!.kind} ${back[0]!.id}: ${back[0]!.refused ?? 'it has a newer one'}`);
  }
  return rows.length;
}

/** Throws unless the account is empty or was filled by this script. */
async function assertDemo(trainer: DemoAccount, client: DemoAccount, names: Set<string>): Promise<void> {
  const theirs = await spacesOf(trainer);
  const personal = theirs.find((s) => s.personal);
  const rows = personal ? await trainer.read(personal.id) : [];
  const filled = rows.some((r) => r.id === MARKER);
  if (!filled) {
    if (rows.length || (await trainer.read()).length) throw new Error('the trainer account holds records this script did not write. Use a new account.');
    for (const s of theirs) if (!s.personal && (!names.has(s.name) || (await trainer.read(s.id)).length)) throw new Error('the trainer account has clients this script did not add. Use a new account.');
  }
  const sam = theirs.find((s) => !s.personal && s.role === 'trainer' && s.name === 'Sam');
  const mine = await spacesOf(client);
  if (sam && mine.some((s) => s.id === sam.id)) return;
  if (mine.length || (await client.read()).length) throw new Error('the client account is already used for something else. Use a new account.');
}

async function setType(account: DemoAccount, type: string): Promise<void> {
  const now = await account.rpc('my_account_type');
  if (now === type) return;
  if (now) throw new Error(`a demo account is set up as ${String(now)}, and the type can't be changed. Use a new account.`);
  await account.rpc('set_account_type', { p_type: type });
}

export interface FillReport {
  written: number;
  spaces: string[];
}

export async function fillDemo(trainer: DemoAccount, client: DemoAccount, now = Date.now()): Promise<FillReport> {
  const demo = buildDemo(now);
  const names = new Set(demo.spaces.flatMap((s) => s.name ?? []));
  await assertDemo(trainer, client, names);
  await setType(trainer, demo.people.trainer.type);
  await setType(client, demo.people.client.type);

  let written = 0;
  const known = await spacesOf(trainer);
  for (const space of demo.spaces) {
    const info =
      known.find((s) => (space.personal ? s.personal : !s.personal && s.role === 'trainer' && s.name === space.name)) ??
      ((await trainer.rpc('create_space', { p_name: space.name ?? 'my programs', p_personal: space.personal })) as SpaceInfo[])[0]!;
    if (space.person === 'client') await join(trainer, client, info);
    written += await fillSpace(trainer, client, space, info, now);
  }
  written += await push(trainer, changes(demo.people.trainer.rows, await trainer.read(), now));
  written += await push(client, changes(demo.people.client.rows, await client.read(), now));
  return { written, spaces: demo.spaces.map((s) => s.name ?? 'my programs') };
}

async function join(trainer: DemoAccount, client: DemoAccount, info: SpaceInfo): Promise<void> {
  if (!(await spacesOf(client)).some((s) => s.id === info.id)) {
    // A code lasts two weeks, so ask for a new one instead of judging the old one by this clock.
    const fresh = ((await trainer.rpc('new_invite_code', { p_space: info.id })) as SpaceInfo[])[0]!;
    const joined = (await client.rpc('join_space', { p_code: fresh.invite_code })) as SpaceInfo[] | null;
    if (!joined?.length) throw new Error('the client could not join the trainer');
  }
  await client.rpc('set_body_share', { p_space: info.id, p_on: true });
  await client.rpc('set_check_in_share', { p_space: info.id, p_on: true });
}

async function fillSpace(trainer: DemoAccount, client: DemoAccount, space: DemoSpace, info: SpaceInfo, now: number): Promise<number> {
  const joined = space.person === 'client';
  // Riley and Jordan have no login here. Their trainer can log for them, but not write their notes.
  const want = joined || space.personal ? space.rows : space.rows.filter((r) => r.kind !== 'exerciseNotes');
  const rows = changes(want, await trainer.read(info.id), now);
  if (!joined) return push(trainer, rows, info.id);
  // The program first: a client can't log against one that isn't there.
  const written = await push(trainer, rows.filter((r) => !CLIENT_KINDS.has(r.kind)), info.id);
  return written + (await push(client, rows.filter((r) => CLIENT_KINDS.has(r.kind)), info.id));
}
