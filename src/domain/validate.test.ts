import 'fake-indexeddb/auto';
import { describe, expect, it } from 'vitest';
import { LiftDB } from '../db/db';
import { FakeRemote } from '../sync/fakeRemote';
import { syncOnce } from '../sync/engine';
import { isValidAccountRecord, isValidRecord } from './validate';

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

  it('takes an interval exercise only with a sane timer, and a timer only on one', () => {
    const tabata = { blocks: [{ kind: 'tabata', work: 20, rest: 10, rounds: 8 }], repeat: 1, restBetween: 0 };
    expect(isValidRecord('exercises', { ...exercise, metric: 'interval', timer: tabata })).toBe(true);
    expect(isValidRecord('exercises', { ...exercise, metric: 'interval' })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, metric: 'interval', timer: { ...tabata, repeat: 1e6 } })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, timer: tabata })).toBe(false);
    const set = { id: 'l', programId: 'p', exerciseId: 'e', setPlanId: 's', week: 1, date: 1, done: true, createdAt: 1, updatedAt: 1 };
    expect(isValidRecord('setLogs', { ...set, actualRounds: 7 })).toBe(true);
    expect(isValidRecord('setLogs', { ...set, actualRounds: -1 })).toBe(false);
  });

  it('checks saved timers and the countdown setting', () => {
    const timer = { blocks: [{ kind: 'work', time: 40, label: 'burpees' }, { kind: 'rest', time: 20 }], repeat: 3, restBetween: 60 };
    expect(isValidAccountRecord('timers', { id: 't', name: 'finisher', timer, createdAt: 1, updatedAt: 1 })).toBe(true);
    expect(isValidAccountRecord('timers', { id: 't', name: 'finisher', timer: { ...timer, blocks: [] }, createdAt: 1, updatedAt: 1 })).toBe(false);
    expect(isValidAccountRecord('timers', { id: 't', timer, createdAt: 1, updatedAt: 1 })).toBe(false);
    expect(isValidAccountRecord('accountSettings', { id: 'settings', countdown: 10, updatedAt: 1 })).toBe(true);
    expect(isValidAccountRecord('accountSettings', { id: 'settings', countdown: 7, updatedAt: 1 })).toBe(false);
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
