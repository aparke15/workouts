import { describe, expect, it } from 'vitest';
import {
  PHONE_SPACE,
  backupFileName,
  backupNudge,
  buildBackup,
  clientTraining,
  daysAgo,
  describeCounts,
  describeSkipped,
  overlay,
  parseBackup,
  planRestore,
  restoreTarget,
  storageLine,
  summarize,
  whenSynced,
  type KindRows,
} from './backup';
import { ACCOUNT_KINDS, RECORD_KINDS, type RecordKind } from './kinds';
import type { BaseRecord } from './types';

const at = (s: string) => new Date(s).getTime();
const NOW = at('2026-12-07T15:00:00');
const text = (f: Parameters<typeof storageLine>[0]) => storageLine(f).map((p) => p.text).join(' · ');

describe('the storage line', () => {
  it('says when it last synced, with a date when not today', () => {
    expect(whenSynced(at('2026-12-07T14:14:00'), NOW)).toBe('today 2:14 pm');
    expect(whenSynced(at('2026-12-06T09:03:00'), NOW)).toBe('yesterday 9:03 am');
    expect(whenSynced(at('2026-12-01T09:03:00'), NOW)).toBe('dec 1');
    expect(whenSynced(at('2025-12-01T09:03:00'), NOW)).toBe('dec 1, 2025');
  });

  it('counts backups in calendar days', () => {
    expect(daysAgo(at('2026-12-07T01:00:00'), NOW)).toBe('today');
    expect(daysAgo(at('2026-12-06T23:00:00'), NOW)).toBe('yesterday');
    expect(daysAgo(at('2026-11-25T10:00:00'), NOW)).toBe('12 days ago');
  });

  it('has every part when they all apply', () => {
    expect(text({ syncOn: true, lastSyncedAt: at('2026-12-07T14:14:00'), waiting: 3, refused: 1, lastExportAt: at('2026-11-25T10:00:00'), now: NOW })).toBe(
      "last synced today 2:14 pm · 3 waiting · 1 couldn't sync · backed up 12 days ago",
    );
  });

  it('drops parts that do not apply', () => {
    expect(text({ syncOn: true, waiting: 0, refused: 0, now: NOW })).toBe('nothing waiting · backed up never');
    expect(text({ syncOn: false, lastSyncedAt: NOW, waiting: 4, refused: 2, now: NOW })).toBe('kept on this phone only · backed up never');
  });

  it("doesn't say nothing's waiting while the space is still coming down", () => {
    expect(text({ syncOn: true, waiting: 0, refused: 0, loading: true, now: NOW })).toBe('still loading this space · backed up never');
    expect(text({ syncOn: true, waiting: 2, refused: 0, loading: true, now: NOW })).toBe('still loading this space · 2 waiting · backed up never');
  });

  it("marks the refused part as bad", () => {
    const parts = storageLine({ syncOn: true, waiting: 0, refused: 2, now: NOW });
    expect(parts.find((p) => p.bad)).toEqual({ text: "2 couldn't sync", bad: true, refused: true });
  });
});

const row = (id: string, updatedAt: number, extra: object = {}): BaseRecord => ({ id, createdAt: 1, updatedAt, ...extra });
/** A goal set by hand at `overrideAt`. */
const goal = (weight: number, overrideAt: number) => ({ override: { weight, propagate: false }, overrideAt });

describe('building a backup', () => {
  it('has every kind, in order, rows by id', () => {
    const b = buildBackup({ source: 'phone', at: 0, spaces: [{ info: { id: 's', name: 'my programs', role: 'trainer', personal: true }, rows: { programs: [row('b', 1), row('a', 1)] } }], account: {} });
    expect(Object.keys(b.spaces[0]!.records)).toEqual([...RECORD_KINDS]);
    expect(Object.keys(b.account)).toEqual([...ACCOUNT_KINDS]);
    expect(b.spaces[0]!.records.programs!.map((r) => r.id)).toEqual(['a', 'b']);
    expect(b.account.bodyEntries).toEqual([]);
    expect(b.exportedAt).toBe('1970-01-01T00:00:00.000Z');
  });

  it("lays only this phone's unpushed rows over the server's, when at least as new", () => {
    const server = { programs: [row('p1', 100, { name: 'server' }), row('p2', 300, { name: 'server' }), row('p3', 100, { name: 'server' })] };
    const phone = { programs: [row('p1', 200, { name: 'phone' }), row('p2', 200, { name: 'phone' }), row('p3', 900, { name: 'pushed long ago' }), row('p4', 1, { name: 'new here' })] };
    const out = overlay(server, phone, new Set(['programs:p1', 'programs:p2', 'programs:p4']));
    expect(Object.fromEntries(out.programs!.map((r) => [r.id, (r as { name?: string }).name]))).toEqual({ p1: 'phone', p2: 'server', p3: 'server', p4: 'new here' });
  });

  it('has the goal set by hand last, from the phone or the server, whichever row is newer', () => {
    const server = { setPlans: [row('sp1', 300, { goalWeight: 50 }), row('sp2', 200, goal(70, 200))] };
    const phone = { setPlans: [row('sp1', 200, goal(80, 200)), row('sp2', 300, { goalWeight: 50, ...goal(60, 100) })] };
    const out = overlay(server, phone, new Set(['setPlans:sp1', 'setPlans:sp2']));
    expect(out.setPlans).toEqual([row('sp1', 301, { goalWeight: 50, ...goal(80, 200) }), row('sp2', 301, { goalWeight: 50, ...goal(70, 200) })]);
  });

  it("keeps a client's training and the structure of programs they trained in", () => {
    const rows = {
      programs: [row('trained', 1), row('later', 1), row('one-offs', 1)],
      days: [row('d1', 1, { programId: 'trained' }), row('d2', 1, { programId: 'later' }), row('d3', 1, { programId: 'one-offs' })],
      setPlans: [row('sp1', 1, { programId: 'trained' }), row('sp2', 1, { programId: 'later' })],
      setLogs: [row('l1', 1, { programId: 'trained' })],
      programStates: [row('later', 1, { programId: 'later' })],
    };
    const out = clientTraining(rows);
    expect(out.programs!.map((r) => r.id)).toEqual(['trained', 'one-offs']);
    expect(out.days!.map((r) => r.id)).toEqual(['d1', 'd3']);
    expect(out.setPlans!.map((r) => r.id)).toEqual(['sp1']);
    expect(out.setLogs).toEqual(rows.setLogs);
    // Not structure: theirs to choose.
    expect(out.programStates).toEqual(rows.programStates);
  });

  it('sums it up without deleted rows or the hidden one-offs program', () => {
    const b = buildBackup({
      source: 'server',
      at: 0,
      spaces: [
        { info: { id: 'a', name: 'my programs', role: 'trainer', personal: true }, rows: { programs: [row('p', 1), row('one-offs', 1), row('x', 1, { deletedAt: 2 })], setLogs: [row('l1', 1, { done: true }), row('l2', 1, { done: false })] } },
        { info: { id: 'b', name: 'sam', role: 'trainer', personal: false }, rows: {} },
        { info: { id: 'c', name: 'anna', role: 'client', personal: false }, rows: {} },
      ],
      account: { bodyEntries: [row('w', 1)], timers: [row('t1', 1), row('t2', 1)] },
    });
    expect(summarize(b)).toEqual(['my programs: 1 program, 1 set', 'sam (client): 0 programs, 0 sets', 'training with your trainer: 0 programs, 0 sets', '1 weigh-in, 2 timers']);
  });

  it('names the file by local date', () => {
    expect(backupFileName(new Date('2026-12-07T23:30:00').getTime())).toBe('workout-guy-backup-2026-12-07.json');
  });
});

describe('restoring', () => {
  const NOW_MS = 1_000_000_000_000;
  const program = (id: string, updatedAt: number, extra: object = {}) => ({ id, name: 'push', weeks: 6, notes: '', isTemplate: false, createdAt: 1, updatedAt, ...extra });
  const timer = { blocks: [{ kind: 'work', time: 40, label: 'burpees' }, { kind: 'rest', time: 20 }], repeat: 3, restBetween: 60 };
  const intervalExercise = {
    id: 'ex1', programId: 'p1', dayId: 'd1', name: 'finisher', order: 0, metric: 'interval', timer, repRange: '1', defaultSets: 1,
    progression: { type: 'none', increment: 0, unit: 'lb' }, restSeconds: 60, weekSetCounts: {}, activeFromWeek: 1, createdAt: 1, updatedAt: 1,
  };
  // What the server leaves of a deleted member's records: ids and timestamps, no name or values.
  const marker = { id: 'gone-log', programId: 'p1', exerciseId: 'ex1', setPlanId: 'sp1', week: 1, createdAt: 1, updatedAt: 5, deletedAt: 5 };
  const file = (records: object, extra: object = {}) => ({
    format: 'liftlog-backup', version: 1, exportedAt: '', source: 'server',
    spaces: [{ id: 's1', name: 'my programs', role: 'trainer', personal: true, records }],
    account: {}, ...extra,
  });
  const parse = (raw: unknown) => parseBackup(JSON.parse(JSON.stringify(raw)) as unknown, NOW_MS);

  describe('reading the file', () => {
    it('reads rows the sync rules take, timers and deletion markers included', () => {
      const { backup, skipped } = parse(file({ programs: [program('p1', 1)], exercises: [intervalExercise], setLogs: [marker] }));
      expect(backup.spaces[0]!.records.exercises).toEqual([intervalExercise]);
      expect(backup.spaces[0]!.records.setLogs).toEqual([marker]);
      expect(skipped).toEqual({ unknownKind: 0, invalid: 0, tooLarge: 0, future: 0 });
    });

    it('refuses what is not a backup, or is from a newer version', () => {
      expect(() => parse({ hello: 'world' })).toThrow("this isn't a workout guy backup");
      expect(() => parse('a string')).toThrow("this isn't a workout guy backup");
      expect(() => parse({ format: 'liftlog', version: 1 })).toThrow("that's one program's export: add it from programs → import file");
      expect(() => parse(file({}, { version: 2 }))).toThrow('this file is from a newer version of the app: reopen it to update, then try again');
      expect(() => parse(file({}, { version: '1' }))).toThrow("this isn't a workout guy backup");
      expect(() => parse(file({}, { spaces: [{ id: 's1', name: 'x', role: 'owner', personal: true, records: {} }] }))).toThrow("this isn't a workout guy backup");
      expect(() => parse(file({}, { account: [] }))).toThrow("this isn't a workout guy backup");
    });

    it('refuses an id twice in one kind, and a list that is not one', () => {
      expect(() => parse(file({ programs: [program('p1', 1), program('p1', 2)] }))).toThrow('a record appears twice');
      expect(() => parse(file({ programs: { p1: program('p1', 1) } }))).toThrow("a list that isn't one");
    });

    it('refuses more rows than the server stores', () => {
      const many = Array.from({ length: 100_001 }, () => ({}));
      expect(() => parse(file({ setLogs: many }))).toThrow(/more than 100,000 records/);
      expect(() => parse(file({}, { account: { bodyEntries: many.slice(0, 20_001) } }))).toThrow(/more than 20,000 records/);
    });

    it("leaves out kinds it doesn't know, and rows the server would refuse", () => {
      const { backup, skipped } = parse(
        file(
          {
            programs: [program('p1', 1), program('big', 1, { notes: 'x'.repeat(99_990) }), program('ahead', NOW_MS + 3 * 86400_000), { id: 'nameless', updatedAt: 1 }, program('x'.repeat(101), 1)],
            checkIns: [{ id: 'c1' }, { id: 'c2' }],
            bodyEntries: [{ id: 'w' }],
          },
          { account: { bodyEntries: [{ id: 'w-2026-11-02', date: '2026-11-02', weight: 180, unit: 'lb', note: 'x'.repeat(10_000), createdAt: 1, updatedAt: 1 }] } },
        ),
      );
      expect(backup.spaces[0]!.records.programs!.map((p) => p.id)).toEqual(['p1']);
      expect(backup.account.bodyEntries).toEqual([]);
      expect(skipped).toEqual({ unknownKind: 3, invalid: 2, tooLarge: 2, future: 1 });
      expect(describeSkipped(skipped)).toBe('left out: 3 this version can’t read yet: update the app and restore again · 2 damaged · 2 too large to sync · 1 dated in the future');
    });

    it('treats a __proto__ key as data, never as a prototype', () => {
      const raw = JSON.parse(`{"format":"liftlog-backup","version":1,"spaces":[{"id":null,"name":"this phone","role":"trainer","personal":true,"records":{"__proto__":[{"id":"x"}],"programs":[{"__proto__":{"polluted":true},"id":"p1","name":"push","weeks":6,"notes":"","isTemplate":false,"createdAt":1,"updatedAt":1}]}}],"account":{}}`) as unknown;
      const { backup, skipped } = parseBackup(raw, NOW_MS);
      expect(skipped.unknownKind).toBe(1);
      expect(({} as { polluted?: boolean }).polluted).toBeUndefined();
      expect((backup.spaces[0]!.records.programs![0] as { polluted?: boolean }).polluted).toBeUndefined();
    });
  });

  describe('where a section can go', () => {
    const personal = { id: 'me', name: 'my programs', role: 'trainer' as const, personal: true };
    const sam = { id: 'sam', name: 'sam', role: 'trainer' as const, personal: false };
    const asClient = { id: 'anna', name: 'anna', role: 'client' as const, personal: false };
    it('anywhere without sync', () => {
      expect(restoreTarget(asClient, { syncOn: false })).toEqual({ ok: true, asClient: false });
    });
    it('into the same space, or your own programs into a new account', () => {
      expect(restoreTarget(sam, { syncOn: true, shown: sam })).toEqual({ ok: true, asClient: false });
      expect(restoreTarget({ ...personal, id: 'old' }, { syncOn: true, shown: personal })).toEqual({ ok: true, asClient: false });
      expect(restoreTarget(PHONE_SPACE, { syncOn: true, shown: personal })).toEqual({ ok: true, asClient: false });
    });
    it('another space asks to switch first', () => {
      expect(restoreTarget(sam, { syncOn: true, shown: personal })).toEqual({ ok: false, why: 'switch to sam (client) to restore it' });
      expect(restoreTarget(personal, { syncOn: true, shown: sam })).toEqual({ ok: false, why: 'switch to my programs to restore it' });
      // A new account, not in a space yet: your own programs go onto the phone, the rest can't.
      expect(restoreTarget(personal, { syncOn: true })).toEqual({ ok: true, asClient: false });
      expect(restoreTarget(sam, { syncOn: true })).toMatchObject({ ok: false });
    });
    it("a client's section only into that same space, as a client", () => {
      expect(restoreTarget(asClient, { syncOn: true, shown: asClient })).toEqual({ ok: true, asClient: true });
      expect(restoreTarget(asClient, { syncOn: true, shown: personal })).toEqual({ ok: false, why: 'switch to your trainer’s space to restore it' });
      expect(restoreTarget(personal, { syncOn: true, shown: asClient })).toMatchObject({ ok: false, why: expect.stringMatching(/you’re the client here/) });
    });
  });

  describe('the merge', () => {
    const local = (rows: Record<string, BaseRecord[]>) => (kind: string, id: string) => rows[kind]?.find((r) => r.id === id);
    const section = (records: object) => ({ records: records as KindRows<RecordKind> });

    it('newer in the file wins; newer here is kept; only on the phone is untouched (examples 1, 2, 5)', () => {
      const here = { programs: [row('p1', 100, { name: 'push' }), row('p9', 1)], setLogs: [row('l1', 300)], bodyEntries: [row('w-2026-12-01', 1)] };
      const plan = planRestore(local(here), section({ programs: [row('p1', 200, { name: 'push day' })], setLogs: [row('l1', 200)] }), { bodyEntries: [row('w-2026-11-02', 1)] });
      expect(plan.put).toEqual([
        { kind: 'programs', row: row('p1', 200, { name: 'push day' }) },
        { kind: 'bodyEntries', row: row('w-2026-11-02', 1) },
      ]);
      expect(plan.space).toMatchObject({ updated: 1, keptNewer: 1, added: 0 });
      expect(plan.account).toMatchObject({ added: 1 });
      expect([...plan.programs]).toEqual(['p1']);
      expect(describeCounts(plan.space)).toBe('updates 1 · 1 already newer here');
    });

    it('deletions: a newer marker in the file deletes; a newer deletion here stays (examples 3, 4)', () => {
      const here = { programs: [row('p2', 400, { deletedAt: 400 })], timers: [row('t1', 300)] };
      const plan = planRestore(local(here), section({ programs: [row('p2', 200)] }), { timers: [row('t1', 500, { deletedAt: 500 })] });
      expect(plan.put).toEqual([{ kind: 'timers', row: row('t1', 500, { deletedAt: 500 }) }]);
      expect(plan.space.keptNewer).toBe(1);
      expect(plan.account).toMatchObject({ updated: 1, deleted: 1 });
      expect(describeCounts(plan.account)).toBe('updates 1 · deletes 1');
    });

    it('a set plan keeps the goal set by hand last, from the file or from here', () => {
      const here = {
        setPlans: [
          row('older file', 200, goal(80, 200)),
          row('newer file', 100, { goalWeight: 45, ...goal(80, 100) }),
          row('worked out since', 300, { goalWeight: 50 }),
          row('from before goals had a time', 300, { goalWeight: 50, override: { weight: 60, propagate: false } }),
        ],
      };
      const file = {
        setPlans: [
          row('older file', 300, { goalWeight: 50, ...goal(70, 100) }),
          row('newer file', 200, { goalWeight: 50, ...goal(70, 200) }),
          row('worked out since', 200, { goalWeight: 45, ...goal(80, 200) }),
          row('from before goals had a time', 200, { override: { weight: 70, propagate: false } }),
        ],
      };
      const plan = planRestore(local(here), section(file), {});
      const merged = [
        row('older file', 301, { goalWeight: 50, ...goal(80, 200) }),
        row('newer file', 200, { goalWeight: 50, ...goal(70, 200) }),
        row('worked out since', 301, { goalWeight: 50, ...goal(80, 200) }),
      ];
      expect(plan.put).toEqual(merged.map((r) => ({ kind: 'setPlans', row: r })));
      expect(plan.space).toMatchObject({ updated: 3, keptNewer: 1 });
      // The same file again finds nothing newer.
      const again = planRestore(local({ setPlans: [...merged, here.setPlans[3]!] }), section(file), {});
      expect(again.put).toEqual([]);
    });

    it('the same file twice writes nothing the second time (example 9)', () => {
      const rows = { programs: [row('p1', 5)], setLogs: [row('l1', 5, { programId: 'p1' })] };
      const plan = planRestore(local(rows), section(rows), {});
      expect(plan.put).toEqual([]);
      expect(plan.space.same).toBe(2);
    });

    it("as a client: only the training and one-off workouts, not the trainer's structure (set plans included)", () => {
      const plan = planRestore(
        local({}),
        section({
          programs: [row('trained', 1), row('one-offs', 1)],
          days: [row('d1', 1, { programId: 'trained' }), row('d2', 1, { programId: 'one-offs' })],
          exercises: [row('e1', 1, { programId: 'trained' })],
          setPlans: [row('sp1', 1, { programId: 'trained' }), row('sp2', 1, { programId: 'one-offs' })],
          setLogs: [row('l1', 1, { programId: 'trained' })],
          programStates: [row('trained', 1, { programId: 'trained' })],
        }),
        {},
        { asClient: true },
      );
      // The trainer's set plans are structure too: goals come back from the restored logs instead.
      expect(plan.put.map((p) => `${p.kind}:${p.row.id}`)).toEqual(['programs:one-offs', 'days:d2', 'setPlans:sp2', 'setLogs:l1', 'programStates:trained']);
      expect(plan.space.trainers).toBe(4);
      expect(plan.programs).toEqual(new Set(['one-offs', 'trained']));
      expect(describeCounts(plan.space)).toBe('adds 5 · 4 your trainer’s to change');
    });
  });
});

describe('the backup nudge', () => {
  const DAY = 86400_000;
  const t0 = 1_000_000_000_000;
  const base = { syncOn: false, firstDataAt: t0, workoutInProgress: false, now: t0 + 30 * DAY };
  it('shows once nothing has left the phone for 30 days', () => {
    expect(backupNudge({ ...base, now: t0 + 29 * DAY })).toBe(false);
    expect(backupNudge(base)).toBe(true);
    expect(backupNudge({ ...base, lastExportAt: t0 + 5 * DAY })).toBe(false);
    expect(backupNudge({ ...base, now: t0 + 35 * DAY, lastExportAt: t0 + 5 * DAY })).toBe(true);
  });
  it('counts a sync as leaving the phone, only with sync', () => {
    expect(backupNudge({ ...base, syncOn: true, lastSyncedAt: base.now - DAY })).toBe(false);
    expect(backupNudge({ ...base, syncOn: true, lastSyncedAt: t0 - DAY })).toBe(true);
    expect(backupNudge({ ...base, syncOn: false, lastSyncedAt: base.now - DAY })).toBe(true);
  });
  it('waits while snoozed, during a workout, and with no data', () => {
    expect(backupNudge({ ...base, snoozedUntil: base.now + 1 })).toBe(false);
    expect(backupNudge({ ...base, snoozedUntil: base.now })).toBe(true);
    expect(backupNudge({ ...base, workoutInProgress: true })).toBe(false);
    expect(backupNudge({ ...base, firstDataAt: undefined })).toBe(false);
  });
});
