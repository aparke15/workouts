import 'fake-indexeddb/auto';
import { describe, expect, it } from 'vitest';
import { LiftDB } from '../db/db';
import { FakeRemote } from '../sync/fakeRemote';
import { syncOnce } from '../sync/engine';
import { isValidRecord } from './validate';

const program = { id: 'p', name: 'block', weeks: 6, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 };
const exercise = {
  id: 'e',
  programId: 'p',
  dayId: 'd',
  name: 'squat',
  order: 0,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  progression: { type: 'double_progression', increment: 5, unit: 'lb' },
  restSeconds: 90,
  weekSetCounts: { 2: 4 },
  activeFromWeek: 1,
  createdAt: 1,
  updatedAt: 1,
};

describe('isValidRecord', () => {
  it('accepts real records and deletion markers', () => {
    expect(isValidRecord('programs', program)).toBe(true);
    expect(isValidRecord('exercises', exercise)).toBe(true);
    expect(isValidRecord('setLogs', { id: 'l', programId: 'p', setPlanId: 's', updatedAt: 5, deletedAt: 5 })).toBe(true);
  });

  it('rejects values that would hang or break the app', () => {
    expect(isValidRecord('programs', { ...program, weeks: 1e9 })).toBe(false);
    expect(isValidRecord('programs', { ...program, weeks: 0 })).toBe(false);
    expect(isValidRecord('programs', { ...program, name: 'x'.repeat(201) })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, defaultSets: 1e9 })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, weekSetCounts: { 2: 1e9 } })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, weekSetCounts: { 9999: 3 } })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, metric: 'vibes' })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, progression: null })).toBe(false);
    expect(isValidRecord('setPlans', { id: 's', programId: 'p', exerciseId: 'e', week: 1, setNumber: 1, goalWeight: Infinity, createdAt: 1, updatedAt: 1 })).toBe(false);
    expect(isValidRecord('programs', { ...program, updatedAt: '1' })).toBe(false);
    expect(isValidRecord('programs', null)).toBe(false);
  });

  it('drops a bad record from another device instead of storing it', async () => {
    const remote = new FakeRemote();
    const other = new LiftDB('validate-other');
    const me = new LiftDB('validate-me');
    await other.programs.add({ ...program, weeks: 1e9, updatedAt: 2 } as never);
    await other.programs.add({ ...program, id: 'ok', updatedAt: 2 } as never);
    await syncOnce(other, remote, 'space');
    await syncOnce(me, remote, 'space');
    expect((await me.programs.toArray()).map((p) => p.id)).toEqual(['ok']);
  });
});
