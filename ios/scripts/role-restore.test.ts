import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { applyRestore, localLookup } from '../../src/db/backup';
import { SHOWN_SPACE, db, setSetting, withoutSyncMark } from '../../src/db/db';
import {
  clientMayPush, parseBackup, planRestore, restoreTarget,
  type BackupSpaceInfo, type RestoreContext, type RestoreCounts, type SkipCounts,
} from '../../src/domain/backup';
import { ALL_KINDS, KINDS, type Kind, type RecordKind } from '../../src/domain/kinds';
import type { BaseRecord } from '../../src/domain/types';
import { phoneSnapshot } from '../../src/sync/backup';
import { REFUSED_PREFIX, refusedRecords } from '../../src/sync/replicator';
import type { SpaceInfo } from '../../src/sync/status';

// Run explicitly with --dir ios after the synthetic Swift SQLite tests.
// No server, session or browser database is used.
interface Transcript {
  file: unknown;
  index: number;
  includeAccount: boolean;
  initial: Partial<Record<Kind, BaseRecord[]>>;
  now: number;
  generated: ReturnType<typeof crypto.randomUUID> | null;
  shown: Pick<SpaceInfo, 'id' | 'role' | 'personal'>;
  asClient: boolean;
  passes: [RestorePass, RestorePass];
}

interface RestorePass {
  merged: number;
  revision: number;
  space: RestoreCounts;
  account: RestoreCounts;
  skipped: SkipCounts;
  rows: { kind: Kind; row: BaseRecord; pending: number | null; refused: string | null }[];
}

afterEach(() => { vi.restoreAllMocks(); });

it('checks the 15 synced v2 destination decisions used by SQLite', () => {
  const fixture = JSON.parse(readFileSync('fixtures/parity/v2/cases/backup-merge-restore.json', 'utf8')) as {
    actions: { args: { section: BackupSpaceInfo; ctx: RestoreContext }; result: unknown }[];
  };
  for (const { args, result } of fixture.actions.slice(9, 24)) {
    expect(restoreTarget(args.section, args.ctx)).toEqual(result);
  }
});

for (const name of ['client', 'personal', 'one-offs', 'regenerate']) {
  it(`matches Swift's ${name} counts and committed payloads on both passes`, async () => {
    const dir = process.env.B3_REPLAY_DIR;
    if (!dir) throw new Error('Generate B3_REPLAY_DIR with the Swift tests first. See ios/README.md.');
    const s = JSON.parse(readFileSync(join(dir, `${name}.json`), 'utf8')) as Transcript;
    await db.delete();
    await db.open();
    for (const k of ALL_KINDS) for (const row of s.initial[k] ?? []) await db.recordTable(k).put(row);
    // Mirror the Swift fixture's pre-restore settlement independently of its results.
    if (name === 'regenerate') {
      await db.syncWrite(async () => {
        expect(await db.recordTable('programs').update('p', { dirty: undefined })).toBe(1);
        await db.settings.put({
          key: REFUSED_PREFIX + ':' + s.shown.id,
          value: JSON.stringify([{ kind: 'programs', id: 'p', reason: 'keep' }]),
        });
      });
    }
    expect(s.passes).toHaveLength(2);
    expect(s.passes[1].merged).toBe(0);
    expect(s.passes[1].revision).toBe(s.passes[0].revision);
    expect(s.passes[1].rows).toEqual(s.passes[0].rows);
    const shown = { ...s.shown, name: 'test', members: 1 };
    await setSetting(SHOWN_SPACE, JSON.stringify(shown));
    vi.spyOn(Date, 'now').mockReturnValue(s.now);
    if (s.generated) vi.spyOn(crypto, 'randomUUID').mockReturnValue(s.generated);
    for (const pass of s.passes) {
      const { backup, skipped } = parseBackup(s.file, s.now);
      expect(skipped).toEqual(pass.skipped);
      const section = backup.spaces[s.index]!;
      const target = restoreTarget(section, { syncOn: true, shown });
      expect(target).toEqual({ ok: true, asClient: s.asClient });
      const plan = planRestore(await localLookup(), section, s.includeAccount ? backup.account : {}, { asClient: s.asClient });
      expect(plan.space).toEqual(pass.space);
      expect(plan.account).toEqual(pass.account);
      expect(plan.put).toHaveLength(pass.merged);
      for (const { kind, row } of plan.put) {
        if (s.asClient && KINDS[kind].set === 'space') expect(clientMayPush(kind as RecordKind, row)).toBe(true);
      }
      expect(await applyRestore(plan)).toBe(pass.merged);
      const snapshot = await phoneSnapshot(db);
      expect(snapshot.spaces[0]).toMatchObject(s.shown);
      // Only trained or one-off client structure occurs in these cases.
      const exported = { ...snapshot.spaces[0]!.records, ...snapshot.account };
      const refused = await refusedRecords(db);
      for (const kind of ALL_KINDS) {
        const rows = pass.rows.filter((r) => r.kind === kind);
        const expected = rows.map((r) => r.row);
        const actual = await db.recordTable(kind).toArray();
        expect(actual.filter((r) => r.dirty === 1).map((r) => r.id), kind)
          .toEqual(rows.filter((r) => r.pending !== null).map((r) => r.row.id));
        expect(refused.filter((r) => r.kind === kind).map((r) => [r.id, r.reason]), kind)
          .toEqual(rows.filter((r) => r.refused !== null).map((r) => [r.row.id, r.refused]));
        expect(actual.map(withoutSyncMark), kind).toEqual(expected);
        expect(exported[kind], kind).toEqual(expected);
      }
    }
  });
}
