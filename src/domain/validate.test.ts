import 'fake-indexeddb/auto';
import { beforeAll, describe, expect, it } from 'vitest';
import { LiftDB } from '../db/db';
import { syncOnce } from '../sync/engine';
import { TestServer } from '../sync/testRemote';
import { START_TIMEOUT_MS } from '../sync/testServer';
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

describe('check-ins', () => {
  const c = { id: 'checkin-2026-12-06', weekStart: '2026-12-06', createdAt: 1, updatedAt: 1 };
  it('takes ratings 1 to 5 and up to 1000 characters, with at least one of them', () => {
    expect(isValidAccountRecord('checkIns', { ...c, sleep: 1, soreness: 5, energy: 3, text: 'fine' })).toBe(true);
    expect(isValidAccountRecord('checkIns', { ...c, text: 'x'.repeat(1000) })).toBe(true);
    expect(isValidAccountRecord('checkIns', { ...c, energy: 0 })).toBe(false);
    expect(isValidAccountRecord('checkIns', { ...c, energy: 6 })).toBe(false);
    expect(isValidAccountRecord('checkIns', { ...c, energy: 2.5 })).toBe(false);
    expect(isValidAccountRecord('checkIns', { ...c, text: 'x'.repeat(1001) })).toBe(false);
    expect(isValidAccountRecord('checkIns', c)).toBe(false); // empty
    expect(isValidAccountRecord('checkIns', { ...c, text: '  ' })).toBe(false);
    expect(isValidAccountRecord('checkIns', { ...c, weekStart: '6 Dec', sleep: 3 })).toBe(false);
    expect(isValidAccountRecord('checkIns', { ...c, deletedAt: 5 })).toBe(true); // a deletion marker
  });
});

describe('isValidRecord', () => {
  it('takes a program with up to 10 tags of up to 30 characters', () => {
    expect(isValidRecord('programs', { ...program, tags: ['beginner', 'hypertrophy'] })).toBe(true);
    expect(isValidRecord('programs', { ...program, tags: [] })).toBe(true);
    expect(isValidRecord('programs', { ...program, tags: Array.from({ length: 11 }, (_, i) => `t${i}`) })).toBe(false);
    expect(isValidRecord('programs', { ...program, tags: ['x'.repeat(31)] })).toBe(false);
    expect(isValidRecord('programs', { ...program, tags: [''] })).toBe(false);
    expect(isValidRecord('programs', { ...program, tags: 'beginner' })).toBe(false);
    expect(isValidRecord('programs', { ...program, tags: [3] })).toBe(false);
  });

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

  it('checks plate settings and an exercise bar', () => {
    const settings = (plates: unknown) => isValidAccountRecord('accountSettings', { id: 'settings', plates, updatedAt: 1 });
    expect(settings({ lb: { bar: 35, plates: [45, 25, 10, 5, 2.5] } })).toBe(true);
    expect(settings({ lb: { bar: 45, plates: [45] }, kg: { bar: 0, plates: [25, 1.25] } })).toBe(true);
    expect(settings({ lb: { bar: -1, plates: [45] } })).toBe(false);
    expect(settings({ lb: { bar: 45, plates: [-5] } })).toBe(false);
    expect(settings({ lb: { bar: 45, plates: [] } })).toBe(false);
    expect(settings({ lb: { bar: 45, plates: [45, 45] } })).toBe(false);
    expect(settings({ lb: { bar: 45, plates: Array.from({ length: 13 }, (_, i) => i + 1) } })).toBe(false);
    expect(settings({ st: { bar: 45, plates: [45] } })).toBe(false);
    expect(settings({ lb: { bar: 45, plates: '45' } })).toBe(false);
    expect(settings([])).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, bar: 'ez' })).toBe(true);
    expect(isValidRecord('exercises', { ...exercise, bar: 'safety' })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, swapOf: 'e1', activeUntilWeek: 1 })).toBe(true);
    expect(isValidRecord('exercises', { ...exercise, swapOf: 42 })).toBe(false);
    expect(isValidRecord('exercises', { ...exercise, swapOf: '' })).toBe(false);
  });

  describe('from the server', () => {
    let server: TestServer;
    beforeAll(async () => {
      server = await TestServer.start();
    }, START_TIMEOUT_MS);

    it('drops a bad record from another device instead of storing it', async () => {
      const { space, trainer } = await server.newSpace();
      const me = new LiftDB('validate-me');
      // Written past the server's checks, as if an old or broken build had got it in.
      await server.ownerWrite(space, { kind: 'programs', id: 'p', data: { ...program, weeks: 1e9, updatedAt: 2 }, updated_at: 2 });
      await server.ownerWrite(space, { kind: 'programs', id: 'ok', data: { ...program, id: 'ok', updatedAt: 2 }, updated_at: 2 });
      await syncOnce(me, server.remote(trainer, space), space);
      expect((await me.programs.toArray()).map((p) => p.id)).toEqual(['ok']);
    });
  });
});
