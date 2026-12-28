// This bundle is created in memory only for the disposable --goals stack.
// The signed-in browser uses the normal sync runner and the Account sheet.
import './peer';
import { createRoot } from 'react-dom/client';
import { db, getSetting, RECORD_KINDS, withoutSyncMark } from '../../src/db/db';
import { applyRestore, localLookup, previewRestore } from '../../src/db/backup';
import { logSet } from '../../src/db/repo';
import { createFromTemplate } from '../../src/db/templates';
import { TEST_TEMPLATE } from '../../src/db/testFixtures';
import type { Backup } from '../../src/domain/backup';
import { countedOnce } from '../../src/domain/training';
import { accountCursorKey } from '../../src/sync/account';
import { phoneSnapshot } from '../../src/sync/backup';
import { cursorKey } from '../../src/sync/engine';
import { edit, type Plan } from '../../src/sync/goal-draft/choice';
import { spaceProtocol } from '../../src/sync/goal-draft/browser';
import { webProtocol } from '../../src/sync/goal-draft/version';
import { refusedRecords, same } from '../../src/sync/replicator';
import { syncNow, unsyncedCount } from '../../src/sync/runner';
import { getSyncStatus, useSyncStatus } from '../../src/sync/status';
import * as sb from '../../src/sync/supabase';
import { SyncGoals } from '../../src/ui/screens/Sync';

function Review() {
  const { goalReview, phase } = useSyncStatus();
  return <main data-phase={phase}>{goalReview && <SyncGoals review={goalReview} />}</main>;
}

function check(ok: unknown): asserts ok {
  if (!ok) throw new Error('Unexpected browser goal state');
}

async function sync(review = false) {
  await syncNow();
  const { phase, goalReview } = getSyncStatus();
  check(phase === (review ? 'error' : 'idle'));
  check(review ? goalReview?.conflict.ordinary === 'owner' && !goalReview.conflict.blocked : !goalReview);
}

const goal = (weight: number) => ({ weight, reps: 5, propagate: false });

async function remote(space: string) {
  const owner = sb.storedUserId();
  check(owner && getSyncStatus().space?.id === space);
  return (await spaceProtocol(owner, () => check(sb.storedUserId() === owner))).remote(space);
}

const peer = {
  async seed() {
    await sb.setAccountType('individual');
    const space = (await sb.createSpace('Goal test', true)).id;
    await sync();
    const day = TEST_TEMPLATE.days[0]!;
    const press = day.exercises!.find(e => e.name === 'overhead press')!;
    const id = await createFromTemplate({ ...TEST_TEMPLATE, weeks: 4, days: [{ ...day, exercises: [press] }] }, 'Training');
    const exercise = (await db.exercises.where('programId').equals(id).first())!.id;
    const slot = exercise + ':w4:s1';
    await db.setPlans.toCollection().modify(row => { (row as Plan).overrideAt = 0; });
    await logSet(exercise + ':w1:s1', { weight: 45, reps: 12 });
    await edit(slot, goal(60));
    await db.accountSettings.add({ id: 'settings', unit: 'lb', countdown: 5, createdAt: 1, updatedAt: 10 });
    await sync();
    return { slot, space };
  },
  async oldClient(space: string, slot: string) {
    const client = sb.supabase()!;
    const before = withoutSyncMark((await db.setPlans.get(slot))!);
    const row = { ...before, override: goal(120), updatedAt: Date.now() };
    const push = { p_space: space, p_rows: [{ kind: 'setPlans', id: slot, data: row, updated_at: row.updatedAt }] };
    const pull = { p_space: space, p_after: 0, p_limit: 100, p_kinds: ['setPlans'] };
    for (const version of [undefined, webProtocol - 1, webProtocol + 1]) {
      const { data, error } = await client.rpc('push_records', { ...push, p_version: version });
      check(data === null && error?.code === 'P1100');
      if (version !== undefined) {
        const page = await client.rpc('pull_goal_records', { ...pull, p_version: version });
        check(page.data === null && page.error?.code === 'P1100');
      }
    }
    const direct = await client.from('records').select('id').eq('space_id', space);
    check(direct.data === null && direct.error?.code === '42501');
    const rows = await (await remote(space)).pull(0, 100, ['setPlans']);
    check(same(rows.find(r => r.id === slot)?.data, before));
  },
  async outsider(space: string, slot: string) {
    const client = sb.supabase()!;
    const args = { p_space: space, p_version: webProtocol };
    for (const result of [
      await client.rpc('goal_context', { ...args, p_id: slot }),
      await client.rpc('pull_goal_records', { ...args, p_after: 0, p_limit: 10, p_kinds: ['setPlans'] }),
      await client.rpc('push_records', { ...args, p_rows: [] }),
    ]) check(result.data === null && result.error?.code === '42501');
  },
  async change(slot: string, weight: number) {
    await edit(slot, goal(weight));
    await sync();
  },
  async clear(slot: string) {
    await edit(slot, undefined);
    await sync();
  },
  async legacy(slot: string) {
    // Equivalent to a pending edit from a restored pre-versioning backup.
    const plan: Plan = { ...(await db.setPlans.get(slot))!, override: goal(95), updatedAt: Date.now() };
    delete plan.overrideAt;
    await db.setPlans.put(plan);
    check(await unsyncedCount() > 0);
  },
  async endSession() {
    // Session expiry leaves this browser's data on disk. End only this
    // browser's Auth session so the iPhone can carry on using its own.
    check(!(await sb.supabase()!.auth.signOut({ scope: 'local' })).error);
    check(!sb.storedUserId());
  },
  async checkOtherAccount() {
    await sb.setAccountType('individual');
    const space = (await sb.createSpace('Separate training', true)).id;
    await sync();
    check(!await unsyncedCount() && !(await refusedRecords(db)).length);
    for (const kind of RECORD_KINDS) check(await db.recordTable(kind).count() === 0);
    check(!await db.accountSettings.count() && !getSyncStatus().goalReview);
    check((await (await remote(space)).pull(0, 100, RECORD_KINDS)).length === 0);
  },
  async paused(space: string, slot: string) {
    const pending = await db.setPlans.get(slot);
    const cursor = await getSetting(cursorKey(space));
    check(pending?.override?.weight === 95 && await unsyncedCount() === 1 && cursor);
    await syncNow();
    const status = getSyncStatus();
    check(status.phase === 'error' && !status.goalReview && status.message.includes('update Workout Guy'));
    check(await getSetting(cursorKey(space)) === cursor && same(pending, await db.setPlans.get(slot)));
    check(await unsyncedCount() === 1);
  },
  async review(slot: string) {
    await sync(true);
    const pair = getSyncStatus().goalReview?.conflict.groups[0]?.sets[0];
    check(pair && pair.local.id === slot && pair.local.override?.weight === 95 && !pair.incoming.override);
    check((await db.setPlans.get(slot))?.override?.weight === 95 && await unsyncedCount() > 0);
  },
  async backup() {
    return phoneSnapshot(db, getSyncStatus().space);
  },
  async restore(backup: Backup) {
    check(!sb.storedUserId() && !await db.programs.count());
    const section = backup.spaces[0]!;
    for (const plan of section.records.setPlans ?? []) delete (plan as Plan).overrideAt;
    Object.assign(section.records.exercises![0]!, { name: 'My earlier press', updatedAt: Date.now() });
    const preview = previewRestore(await localLookup(), section, {});
    check(preview.put.length && await applyRestore(preview) === preview.put.length);
  },
  async firstLoad() {
    await syncNow();
    const conflict = getSyncStatus().goalReview?.conflict;
    check(conflict?.blocked && !conflict.ordinary && conflict.copies.length === 1);
  },
  async snapshot(space: string, slot: string, copied = false) {
    await sync();
    check(!await unsyncedCount() && !(await refusedRecords(db)).length);
    const remoteRows = await (await remote(space)).pull(0, 100, RECORD_KINDS);
    const tables: Record<string, unknown[]> = {};
    for (const kind of RECORD_KINDS) {
      const local = (await db.recordTable(kind).toArray()).map(row => withoutSyncMark(row));
      const stored = remoteRows.filter(r => r.kind === kind).map(r => r.data)
        .sort((a, b) => a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
      check(same(local, stored));
      tables[kind] = stored;
    }
    const cursor = JSON.parse((await getSetting(cursorKey(space))) ?? 'null');
    check(!cursor.catchUp && cursor.rev === remoteRows.at(-1)?.rev);
    const account = JSON.parse((await getSetting(accountCursorKey(sb.storedUserId()!))) ?? 'null');
    const preferences = await sb.accountRemote.pull(0, 100, ['accountSettings']);
    const settings = (await db.accountSettings.toArray()).map(row => withoutSyncMark(row));
    check(!account.catchUp && account.rev === preferences.at(-1)?.rev);
    check(settings.length === 1 && same(settings, preferences.map(row => row.data)));
    const plan = remoteRows.find(r => r.kind === 'setPlans' && r.id === slot);
    const logs = remoteRows.filter(r => r.kind === 'setLogs');
    const original = logs.find(r => !r.id.startsWith('devcopy-'));
    check(plan && original && logs.length === (copied ? 2 : 1));
    check(countedOnce(await db.setLogs.toArray()).length === 1);
    if (copied) {
      const copy = (await db.programs.toArray()).find(p => p.id.startsWith('devcopy-'));
      check(copy && await db.programs.count() === 2);
      const copiedSlot = (await db.setPlans.where('programId').equals(copy.id).toArray())
        .find(row => row.week === 4 && row.setNumber === 1);
      check(copiedSlot?.override?.weight === 60);
      check((await db.exercises.where('programId').equals(copy.id).first())?.name === 'My earlier press');
    }
    const data = plan.data as Plan;
    check(data.overrideAt && data.overrideAt > 0);
    return { state: { tables, settings, spaceCursor: cursor.rev, accountCursor: account.rev },
      rev: plan.rev, manual: data.overrideAt, weight: data.override?.weight ?? null, logRev: original.rev };
  },
};

declare global { interface Window { goalPeer: typeof peer } }
window.goalPeer = peer;
createRoot(document.body.appendChild(document.createElement('div'))).render(<Review />);
