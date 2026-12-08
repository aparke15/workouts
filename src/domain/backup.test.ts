import { describe, expect, it } from 'vitest';
import { backupFileName, buildBackup, clientTraining, overlay, summarize, daysAgo, storageLine, whenSynced } from './backup';
import { ACCOUNT_KINDS, RECORD_KINDS } from './kinds';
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

  it("marks the refused part as bad", () => {
    const parts = storageLine({ syncOn: true, waiting: 0, refused: 2, now: NOW });
    expect(parts.find((p) => p.bad)).toEqual({ text: "2 couldn't sync", bad: true, refused: true });
  });
});

const row = (id: string, updatedAt: number, extra: object = {}): BaseRecord => ({ id, createdAt: 1, updatedAt, ...extra });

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
