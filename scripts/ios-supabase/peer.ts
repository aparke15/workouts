// Bundled only in memory by the isolated test. Use the normal browser
// repositories, Supabase adapter and sync runner, including IndexedDB.
import { db, getSetting, RECORD_KINDS, withoutSyncMark } from '../../src/db/db';
import type { RecordKind, RowOf } from '../../src/domain/kinds';
import type { BodyEntry, Program } from '../../src/domain/types';
import { accountCursorKey } from '../../src/sync/account';
import { cursorKey } from '../../src/sync/engine';
import { refusedRecords } from '../../src/sync/replicator';
import { syncNow, unsyncedCount } from '../../src/sync/runner';
import { getSyncStatus } from '../../src/sync/status';
import * as sb from '../../src/sync/supabase';

function program(id: string): Program {
  return { id, name: 'Web plan', notes: '', isTemplate: false, weeks: 4, createdAt: 1, updatedAt: 10 };
}

async function sync() {
  await syncNow();
  if (getSyncStatus().phase !== 'idle') throw new Error('Web sync did not settle');
}

async function cursor(key: string) {
  const value = JSON.parse((await getSetting(key)) ?? 'null');
  if (!Number.isSafeInteger(value?.rev) || value.catchUp) throw new Error('Unsettled web cursor');
  return value.rev as number;
}

type Tables = { [K in RecordKind]: RowOf<K>[] };

async function personalRows(space: string) {
  const records = await sb.supabaseRemote(space).pull(0, 100, RECORD_KINDS);
  const settings = await sb.accountRemote.pull(0, 100, ['accountSettings']);
  return {
    // IndexedDB and Swift both use UTF-16 key order within a table.
    tables: Object.fromEntries(RECORD_KINDS.map(kind => [kind, records.filter(row => row.kind === kind)
      .map(row => row.data).sort((a, b) => a.id < b.id ? -1 : a.id > b.id ? 1 : 0)])) as Tables,
    settings: settings.map(row => row.data),
    spaceCursor: records.at(-1)?.rev, accountCursor: settings.at(-1)?.rev,
  };
}

const sessionKey = () => Object.keys(localStorage).find(key => key.endsWith('-auth-token'))!;

/** When this browser thinks its access token runs out. The server still has its own answer. */
function setExpiry(seconds: number) {
  const session = JSON.parse(localStorage.getItem(sessionKey())!);
  localStorage.setItem(sessionKey(), JSON.stringify({ ...session, expires_at: Math.floor(Date.now() / 1000) + seconds }));
}

async function renew() {
  const { data, error } = await sb.supabase()!.auth.refreshSession();
  if (error || !data.session) throw new Error('The session did not renew');
}

const peer = {
  send: sb.sendCode,
  verify: sb.verifyCode,
  signOut: sb.signOut,
  async rejectCode(email: string, code: string) {
    try {
      await sb.verifyCode(email, code);
    } catch (e) {
      if (e instanceof Error && /invalid|expired/i.test(e.message)) return;
      throw new Error('Unexpected code rejection');
    }
    throw new Error('Unexpected acceptance');
  },
  async seed() {
    await sb.setAccountType('individual');
    const space = await sb.createSpace('My programs', true);
    await sync();
    await db.programs.bulkAdd([program('first'), program('second'), { ...program('gone'), deletedAt: 10 }]);
    await db.accountSettings.add({ id: 'settings', unit: 'kg', countdown: 5, createdAt: 1, updatedAt: 10 });
    await sync();
    if (getSyncStatus().space?.id !== space.id) throw new Error('Unexpected space');
    return space.id;
  },
  async edit() {
    // Both browsers and Swift work from revision 10. Each wins one row.
    await db.programs.update('first', { name: 'Earlier web edit', updatedAt: 20 });
    await db.programs.update('second', { name: 'Later web edit', updatedAt: 40 });
    await sync();
  },
  async snapshot(space: string) {
    await sync();
    const owner = sb.storedUserId();
    if (!owner || getSyncStatus().space?.id !== space) throw new Error('Scope changed');
    const web = {
      tables: Object.fromEntries(await Promise.all(RECORD_KINDS.map(async kind => [
        kind, (await db[kind].toArray()).map(row => withoutSyncMark(row)),
      ]))) as Tables,
      settings: (await db.accountSettings.toArray()).map(row => withoutSyncMark(row)),
      spaceCursor: await cursor(cursorKey(space)), accountCursor: await cursor(accountCursorKey(owner)),
    };
    return { web, server: await personalRows(space), pending: await unsyncedCount(), refused: (await refusedRecords(db)).length };
  },
  async newTrainer(personal: string) {
    const other = await personalRows(personal);
    if (Object.values(other.tables).some(rows => rows.length) || other.settings.length) throw new Error('Cross-account records');
    await sb.setAccountType('trainer');
    const space = await sb.createSpace('Practice', false);
    const plan = program('assigned');
    await sb.supabaseRemote(space.id).push([{ kind: 'programs', id: plan.id, data: plan, updated_at: plan.updatedAt }]);
    if (!space.inviteCode) throw new Error('No invitation');
    return { id: space.id, invite: space.inviteCode };
  },
  async join(invite: string) {
    const space = await sb.joinSpace(invite);
    const client = sb.supabase()!;
    const plan = program('blocked');
    // Even authenticated clients cannot write a table directly. The RPC
    // also refuses to let a client add a program in a trainer's space.
    const direct = await client.from('records').insert({
      space_id: space.id, kind: 'programs', id: plan.id, data: plan, updated_at: plan.updatedAt, rev: 1,
    });
    if (direct.error?.code !== '42501') throw new Error('Missing direct write refusal');
    const rpc = await client.rpc('push_records', {
      p_space: space.id, p_rows: [{ kind: 'programs', id: plan.id, data: plan, updated_at: plan.updatedAt }],
    });
    if (rpc.error?.code !== '42501') throw new Error('Missing RPC refusal');
    const body: BodyEntry = { id: 'w-2026-01-01', date: '2026-01-01', weight: 70, unit: 'kg', createdAt: 1, updatedAt: 10 };
    await sb.accountRemote.push([{ kind: 'bodyEntries', id: body.id, data: body, updated_at: body.updatedAt }]);
    return space.id;
  },
  share: sb.setBodyShare,
  async shared(space: string) {
    return (await sb.sharedBodyEntries(space)).length;
  },
  async revoke(space: string) {
    await sb.removeClient(space);
  },
  async programs(space: string) {
    return (await sb.supabaseRemote(space).pull(0, 100, ['programs'])).map(row => row.id);
  },
  async logRevisions(space: string) {
    const logs = await sb.supabaseRemote(space).pull(0, 100, ['setLogs']);
    return logs.map(({ id, rev }) => ({ id, rev }));
  },
  async seedSecondAccount() {
    const space = await sb.createSpace('Trainer personal', true);
    const remote = sb.supabaseRemote(space.id);
    await remote.push(['remote-a', 'remote-b'].map(id => ({
      kind: 'programs' as const, id, data: program(id), updated_at: 10,
    })));
    return space.id;
  },
  async checkSecondAccount(space: string) {
    const { tables, settings } = await personalRows(space);
    if (tables.programs.map(p => p.id).join(',') !== 'local-only,remote-a,remote-b'
      || tables.days.length !== 1 || tables.days[0]?.id !== 'local-day-two'
      || tables.workouts.length || tables.setLogs.length || settings.length) {
      throw new Error('Unexpected second account records');
    }
  },
  async checkDeleted(own: string, client: string) {
    // This browser still holds an access token that hasn't expired. It must
    // read nothing, create nothing and not renew.
    if ((await sb.mySpaces()).length) throw new Error('A deleted account still has spaces');
    for (const space of [own, client]) {
      const rows = await sb.supabaseRemote(space).pull(0, 100, RECORD_KINDS);
      if (rows.length) throw new Error('A deleted account still reads records');
    }
    const created = await sb.createSpace('After deletion', true).then(() => true, () => false);
    if (created) throw new Error('A deleted account created a space');
    const { data, error } = await sb.supabase()!.auth.refreshSession();
    if (data.session || !error) throw new Error('A deleted account renewed its session');
  },
  /** Asks for a code with an answer Cloudflare refuses. The app says so in words a person can act on. */
  async refusedCheck(email: string, answer: string) {
    const { error } = await sb.supabase()!.auth.signInWithOtp({ email, options: { captchaToken: answer } });
    if (error?.code !== 'captcha_failed') throw new Error('The check was not refused');
    const shown = await sb.sendCode(email, answer).then(() => '', (e: unknown) => e instanceof Error ? e.message : '');
    if (shown !== sb.CHECK_REFUSED || sb.storedUserId()) throw new Error('Unexpected refusal');
  },
  async blockedCode(email: string, code: string) {
    const shown = await sb.verifyCode(email, code).then(() => '', (e: unknown) => e instanceof Error ? e.message : '');
    if (shown !== sb.ACCOUNT_BLOCKED || sb.storedUserId()) throw new Error('Unexpected answer for a blocked account');
  },
  account: () => sb.storedUserId() ?? '',
  /**
   * The browser is killed after a renewal and before it saves the new tokens. It comes back with
   * the old ones, once its access token has run out: before that it has no reason to renew.
   */
  async loseRenewal(times: number) {
    const before = localStorage.getItem(sessionKey())!;
    for (let i = 0; i < times; i++) await renew();
    localStorage.setItem(sessionKey(), before);
    setExpiry(-1);
  },
  renew,
  setExpiry,
  /** An edit that hasn't been sent. */
  async editSettings(countdown: 3 | 10) {
    await db.accountSettings.update('settings', { countdown, updatedAt: Date.now() });
    return unsyncedCount();
  },
  async syncState() {
    await syncNow();
    return { phase: getSyncStatus().phase, pending: await unsyncedCount(), countdown: (await db.accountSettings.get('settings'))?.countdown };
  },
  /** What the server holds, with the version of each row. */
  async serverLogs(space: string) {
    return (await sb.supabaseRemote(space).pull(0, 100, ['setLogs'])).map(row => ({ id: row.id, rev: row.rev, data: row.data }));
  },
  async checkLogout() {
    // A global sign-out must also invalidate this browser's refresh grant.
    const { data, error } = await sb.supabase()!.auth.refreshSession();
    if (data.session || !error || ![400, 401, 403].includes(error.status ?? 0)) {
      throw new Error('Web renewal after global sign-out was not refused');
    }
  },
};

declare global {
  interface Window { workoutPeer: typeof peer }
}

window.workoutPeer = peer;
