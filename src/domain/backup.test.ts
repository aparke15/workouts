import { describe, expect, it } from 'vitest';
import { daysAgo, storageLine, whenSynced } from './backup';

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
