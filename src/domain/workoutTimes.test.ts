import { describe, expect, it } from 'vitest';
import { fromLocalInput, retime, timesProblem, toLocalInput } from './workoutTimes';

const w = { startedAt: 1_000, endedAt: 11_000, activeMs: 8_000 };

describe('workout times', () => {
  it('resets the time to the whole span when the start or end moves, unless it is set too', () => {
    expect(retime(w, {})).toEqual(w);
    expect(retime(w, { endedAt: 11_000 })).toEqual(w);
    expect(retime(w, { endedAt: 6_000 })).toEqual({ startedAt: 1_000, endedAt: 6_000, activeMs: 5_000 });
    expect(retime(w, { startedAt: 3_000 })).toEqual({ startedAt: 3_000, endedAt: 11_000, activeMs: 8_000 });
    expect(retime(w, { endedAt: 6_000, activeMs: 4_000 })).toEqual({ startedAt: 1_000, endedAt: 6_000, activeMs: 4_000 });
  });

  it('says what is wrong with impossible times', () => {
    expect(timesProblem(w, 20_000)).toBeUndefined();
    expect(timesProblem({ ...w, endedAt: 500 }, 20_000)).toMatch(/end after/);
    expect(timesProblem(w, 5_000)).toMatch(/future/);
    expect(timesProblem({ ...w, activeMs: 10_001 }, 20_000)).toMatch(/longer than/);
    expect(timesProblem({ ...w, activeMs: -1 }, 20_000)).toMatch(/negative/);
    expect(timesProblem({ ...w, startedAt: NaN }, 20_000)).toMatch(/enter/);
  });

  it('reads and writes datetime-local values in local time', () => {
    const t = new Date(2026, 11, 7, 6, 5).getTime();
    expect(toLocalInput(t + 30_000)).toBe('2026-12-07T06:05');
    expect(fromLocalInput('2026-12-07T06:05')).toBe(t);
    expect(fromLocalInput('')).toBeNaN();
  });
});
