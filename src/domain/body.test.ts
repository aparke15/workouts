import { describe, expect, it } from 'vitest';
import { bodyTrend, trendChange } from './body';
import type { BodyEntry } from './types';

const e = (date: string, weight: number | undefined, extra: Partial<BodyEntry> = {}): BodyEntry => ({
  id: `w-${date}`,
  date,
  weight,
  unit: 'lb',
  createdAt: 1,
  updatedAt: 1,
  ...extra,
});

describe('bodyTrend', () => {
  it('averages the weigh-ins of the 7 days ending each day, in the asked-for unit', () => {
    const pts = bodyTrend([e('2026-11-03', 182), e('2026-11-01', 180), e('2026-11-08', 184), e('2026-11-09', 82, { unit: 'kg' })], 'lb');
    expect(pts.map((p) => p.date)).toEqual(['2026-11-01', '2026-11-03', '2026-11-08', '2026-11-09']);
    expect(pts.map((p) => p.average)).toEqual([180, 181, 183, 182.3]);
    expect(pts[3]!.weight).toBeCloseTo(180.8, 1);
  });

  it('keeps body-fat-only days without a weight or average, and leaves out deleted ones', () => {
    const pts = bodyTrend([e('2026-11-01', 180), e('2026-11-02', undefined, { bodyFat: 18 }), e('2026-11-03', 999, { deletedAt: 5 })], 'lb');
    expect(pts).toEqual([
      expect.objectContaining({ date: '2026-11-01', average: 180 }),
      expect.objectContaining({ date: '2026-11-02', weight: undefined, average: undefined, bodyFat: 18 }),
    ]);
  });

  it('says how much the average moved over a stretch of days', () => {
    const pts = bodyTrend([e('2026-11-01', 180), e('2026-11-08', 178), e('2026-11-15', 176)], 'lb');
    expect(trendChange(pts, 7)).toBe(-2);
    expect(trendChange(pts, 30)).toBeUndefined();
  });
});
