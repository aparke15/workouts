import { describe, expect, it } from 'vitest';
import { trainingByDay } from './calendar';
import { LIMITS } from './checks';
import { deviceCopyName } from './deviceCopy';
import { copiedIdFor, copyDepth, exerciseNoteIdFor, isCopiedId, noteReplyIdFor, originOf, planIdFor } from './ids';
import { countedOnce } from './training';
import type { SetLog, Workout } from './types';

const uuid = '3f2b8c1e-7a44-4d0e-9b1a-0c5d6e7f8a9b';
const fresh = (n: number) => `${n}`.repeat(8) + '-0000-4000-8000-000000000000';

describe('copied ids', () => {
  it('name the record they came from, through copies of copies', () => {
    const a = copiedIdFor(uuid, fresh(1));
    const b = copiedIdFor(a, fresh(2));
    expect([uuid, a, b].map(isCopiedId)).toEqual([false, true, true]);
    expect([uuid, a, b].map(copyDepth)).toEqual([0, 1, 2]);
    expect([a, b].map(originOf)).toEqual([uuid, uuid]);
  });

  it('always leave room for the longest slot', () => {
    let id = uuid;
    for (let i = 1; i < 9; i++) {
      id = copiedIdFor(id, fresh(i));
      expect(originOf(id)).toBe(uuid);
      for (const slot of [planIdFor(id, LIMITS.weeks, LIMITS.sets), exerciseNoteIdFor(id, LIMITS.weeks), noteReplyIdFor(id, LIMITS.weeks)]) expect(slot.length).toBeLessThanOrEqual(LIMITS.id);
    }
    // Too long to name: an unlinked id rather than one the server refuses.
    expect(copiedIdFor('x'.repeat(100), fresh(1))).toBe(fresh(1));
  });
});

it('names a copy for the device and day, within the limit, without piling up', () => {
  const at = new Date(2026, 11, 5, 23, 59).getTime();
  expect(deviceCopyName('block', at)).toBe('block (device copy 2026-12-05)');
  expect(deviceCopyName('block (device copy 2025-01-01)', at)).toBe('block (device copy 2026-12-05)');
  expect(deviceCopyName('x'.repeat(200), at)).toHaveLength(LIMITS.name);
});

describe('countedOnce', () => {
  const a = copiedIdFor('a', fresh(1));
  it('counts the original, or the nearest copy once it is gone', () => {
    const aa = copiedIdFor(a, fresh(2));
    expect(countedOnce([{ id: aa }, { id: a }, { id: 'a' }, { id: 'b' }])).toEqual([{ id: 'a' }, { id: 'b' }]);
    expect(countedOnce([{ id: aa }, { id: a }])).toEqual([{ id: a }]);
  });
  it('counts a done set over a skipped original', () => {
    expect(countedOnce([{ id: 'a', done: false }, { id: a, done: true }])).toEqual([{ id: a, done: true }]);
  });
});

describe('the calendar', () => {
  const base = { createdAt: 1, updatedAt: 1 };
  const at = new Date(2026, 5, 1, 12).getTime();
  const c = (id: string) => copiedIdFor(id, fresh(1));
  const log = (id: string, side: (id: string) => string, date = at): SetLog => ({ ...base, id, programId: side('p'), exerciseId: side('e'), setPlanId: side('e') + ':w1:s1', week: 1, date, done: true });
  const workout = (id: string, side: (id: string) => string): Workout => ({ ...base, id, programId: side('p'), dayId: side('d'), week: 1, startedAt: at, endedAt: at + 1000, activeMs: 1000 });
  const same = (id: string) => id;
  const shown = (workouts: Workout[], logs: SetLog[]) => {
    const both = <T,>(f: (side: (id: string) => string) => T) => [f(same), f(c)];
    return [...trainingByDay({ workouts, logs, days: both((s) => ({ id: s('d'), name: 'push' })), programs: both((s) => ({ id: s('p'), name: s('p') })), exercises: both((s) => ({ id: s('e'), dayId: s('d') })) }).values()].flat().map((d) => d.programId);
  };
  it('shows a day finished on one side and only logged on the other once', () => {
    expect(shown([workout('w', same)], [log(c('x'), c)])).toEqual(['p']);
    expect(shown([workout(c('w'), c)], [log('y', same)])).toEqual([c('p')]);
  });
  it('shows new training in either program', () => {
    expect(shown([workout('w', same)], [log('new', c)])).toEqual(['p', c('p')]);
    expect(shown([workout(c('w'), c)], [log('new', same, at + 86_400_000)])).toEqual([c('p'), 'p']);
  });
});
