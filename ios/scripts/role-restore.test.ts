import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { applyRestore, localLookup } from '../../src/db/backup';
import { db, withoutSyncMark } from '../../src/db/db';
import {
  clientMayPush, parseBackup, planRestore, restoreTarget,
  type BackupSpaceInfo, type RestoreContext, type RestoreCounts, type SkipCounts,
} from '../../src/domain/backup';
import { ALL_KINDS, KINDS, type Kind, type RecordKind } from '../../src/domain/kinds';
import type { BaseRecord } from '../../src/domain/types';
import { phoneSnapshot } from '../../src/sync/backup';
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
  space: RestoreCounts;
  account: RestoreCounts;
  skipped: SkipCounts;
  rows: { kind: Kind; row: BaseRecord }[];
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
    const { backup, skipped } = parseBackup(s.file, s.now);
    expect(skipped).toEqual(s.skipped);
    const section = backup.spaces[s.index]!;
    const shown = { ...s.shown, name: 'test', members: 1 };
    const target = restoreTarget(section, { syncOn: true, shown });
    expect(target).toEqual({ ok: true, asClient: s.asClient });
    vi.spyOn(Date, 'now').mockReturnValue(s.now);
    if (s.generated) vi.spyOn(crypto, 'randomUUID').mockReturnValue(s.generated);
    for (const pass of [1, 2]) {
      const plan = planRestore(await localLookup(), section, s.includeAccount ? backup.account : {}, { asClient: s.asClient });
      if (pass === 1) {
        expect(plan.space).toEqual(s.space);
        expect(plan.account).toEqual(s.account);
        for (const { kind, row } of plan.put) {
          if (s.asClient && KINDS[kind].set === 'space') expect(clientMayPush(kind as RecordKind, row)).toBe(true);
        }
      }
      const merged = await applyRestore(plan);
      expect(merged).toBe(pass === 1 ? s.space.added + s.space.updated + s.account.added + s.account.updated : 0);
      for (const kind of ALL_KINDS) {
        const actual = (await db.recordTable(kind).toArray()).map(withoutSyncMark);
        expect(actual, kind).toEqual(s.rows.filter((r) => r.kind === kind).map((r) => r.row));
      }
    }
    const snapshot = await phoneSnapshot(db, shown);
    expect(snapshot.spaces[0]).toMatchObject(s.shown);
    // These transcripts contain only trained or one-off client structure.
    // All of it should survive the web phone snapshot filter.
    const exported = { ...snapshot.spaces[0]!.records, ...snapshot.account };
    for (const kind of ALL_KINDS) {
      expect(exported[kind], kind).toEqual(s.rows.filter((r) => r.kind === kind).map((r) => r.row));
    }
  });
}
