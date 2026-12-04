import { describe, expect, it } from 'vitest';
import { sinceLabel, summarizeClient } from './clients';
import type { Program, ProgramState, Workout } from './types';

// Wednesday 4 November 2026, noon.
const NOW = new Date(2026, 10, 4, 12).getTime();
const DAY = 86400_000;
const at = (daysAgo: number) => new Date(2026, 10, 4 - daysAgo, 9).getTime();
const base = { createdAt: 0, updatedAt: 0 };
const program = (id: string, extra: Partial<Program> = {}): Program => ({ ...base, id, name: id, weeks: 6, startDate: 0, ...extra }) as Program;
const state = (programId: string, status: ProgramState['status'], updatedAt: number): ProgramState =>
  ({ ...base, id: `s-${programId}`, programId, status, updatedAt }) as ProgramState;
const workout = (id: string, daysAgo: number): Workout => ({
  ...base,
  id,
  programId: 'a',
  dayId: 'd',
  week: 1,
  startedAt: at(daysAgo) - 3600_000,
  endedAt: at(daysAgo),
  activeMs: 3600_000,
});
const empty = { programs: [], states: [], days: [], exercises: [], workouts: [], logs: [] };

describe('summarizeClient', () => {
  it('counts days trained per week, this week last, and when they last trained', () => {
    // This week runs Sunday 1 Nov to today: 0 and 2 days ago. Last week: 5 and 8 days ago
    // (Fri 30 Oct, Tue 27 Oct). Two workouts on one day count as one day.
    const workouts = [workout('w1', 0), workout('w2', 2), workout('w3', 5), workout('w4', 8), workout('w5', 8), workout('w6', 40)];
    const s = summarizeClient({ ...empty, programs: [program('a')], workouts }, NOW);
    expect(s.weeks).toEqual([0, 0, 2, 2]);
    expect(s.lastTrained).toBe(new Date(2026, 10, 4).getTime());
  });

  it('lists the current program of each type, newest state winning, and skips drafts and templates', () => {
    const programs = [program('old'), program('new'), program('run', { type: 'cardio' }), program('draft', { draft: true }), program('ended')];
    const states = [state('old', 'active', 1), state('new', 'active', 2), state('run', 'active', 1), state('draft', 'active', 3), state('ended', 'ended', 4)];
    expect(summarizeClient({ ...empty, programs, states }, NOW).active).toEqual([
      { name: 'new', type: 'strength' },
      { name: 'run', type: 'cardio' },
    ]);
  });

  it('has nothing for a client who has logged nothing', () => {
    expect(summarizeClient(empty, NOW)).toEqual({ lastTrained: undefined, weeks: [0, 0, 0, 0], active: [] });
  });
});

describe('sinceLabel', () => {
  const day = (n: number) => new Date(2026, 10, 4 - n).getTime();
  it('reads naturally', () => {
    expect(sinceLabel(day(0), NOW)).toBe('today');
    expect(sinceLabel(day(1), NOW)).toBe('yesterday');
    expect(sinceLabel(day(9), NOW)).toBe('9 days ago');
    expect(sinceLabel(day(20), NOW)).toBe('2 weeks ago');
    expect(sinceLabel(NOW - 90 * DAY, NOW)).toMatch(/2026/);
  });
});
