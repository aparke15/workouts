import { describe, expect, it } from 'vitest';
import { hasAnything, latestCheckIn, previousWeekKey, ratingsLine, weekStartKey } from './checkIns';
import type { CheckIn } from './types';

const checkIn = (weekStart: string, extra: Partial<CheckIn> = {}): CheckIn => ({ id: `checkin-${weekStart}`, weekStart, createdAt: 1, updatedAt: 1, sleep: 3, ...extra });
// Wednesday 9 December 2026: the week began Sunday 6 December.
const WED = new Date(2026, 11, 9, 12).getTime();

describe('check-ins', () => {
  it('keys a week by its local Sunday', () => {
    expect(weekStartKey(WED)).toBe('2026-12-06');
    expect(weekStartKey(new Date(2026, 11, 6, 0, 5).getTime())).toBe('2026-12-06');
    expect(weekStartKey(new Date(2026, 11, 5, 23, 55).getTime())).toBe('2026-11-29');
    expect(previousWeekKey('2026-12-06')).toBe('2026-11-29');
    // Across a daylight-saving change and a year end.
    expect(previousWeekKey('2026-11-08')).toBe('2026-11-01');
    expect(previousWeekKey('2027-01-03')).toBe('2026-12-27');
  });

  it("picks this week's check-in, else last week's, never a deleted or older one", () => {
    expect(latestCheckIn([checkIn('2026-11-29'), checkIn('2026-12-06', { energy: 5 })], WED)).toMatchObject({ thisWeek: true, c: { energy: 5 } });
    expect(latestCheckIn([checkIn('2026-11-29')], WED)).toMatchObject({ thisWeek: false, c: { weekStart: '2026-11-29' } });
    expect(latestCheckIn([checkIn('2026-12-06', { deletedAt: 5 }), checkIn('2026-11-22')], WED)).toBeUndefined();
    expect(latestCheckIn([], WED)).toBeUndefined();
  });

  it('needs one rating or some text, and reads as one line', () => {
    expect(hasAnything({})).toBe(false);
    expect(hasAnything({ text: '   ' })).toBe(false);
    expect(hasAnything({ text: 'knee' })).toBe(true);
    expect(hasAnything({ soreness: 1 })).toBe(true);
    expect(ratingsLine({ sleep: 4, soreness: 2, energy: 3 })).toBe('sleep 4 · soreness 2 · energy 3');
    expect(ratingsLine({ energy: 1 })).toBe('energy 1');
  });
});
