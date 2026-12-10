import { describe, expect, it } from 'vitest';
import { ENDING_WEEKS, MISSED_DAYS, NOTES_DAYS, endingSoon, flagText, flagsFor, lastWeekAdherence, notesToAnswer, sinceLabel, sortNeedsAttention, summarizeClient, type ClientRecords } from './clients';
import { ONE_OFFS_ID } from './oneOff';
import type { Day, Exercise, ExerciseNote, NoteReply, Program, ProgramState, SetLog, Workout } from './types';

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
    expect(summarizeClient(empty, NOW)).toEqual({ lastTrained: undefined, weeks: [0, 0, 0, 0], active: [], lastWeek: undefined, flags: [] });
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

// ---------- flags ----------

// Wednesday 9 December 2026. Last complete week: Sunday 29 Nov to Saturday 5 Dec.
const WED = new Date(2026, 11, 9, 12).getTime();
const on = (month: number, date: number, hour = 9) => new Date(2026, month, date, hour).getTime();
const NOV1 = on(10, 1);

const day = (id: string, programId = 'p'): Day => ({ ...base, id, programId, name: id, order: 0, type: 'strength' });
const exercise = (id: string, dayId: string, extra: Partial<Exercise> = {}, programId = 'p'): Exercise =>
  ({ ...base, id, programId, dayId, name: id, order: 0, metric: 'weight_reps', repRange: '8', defaultSets: 3, restSeconds: 60, weekSetCounts: {}, activeFromWeek: 1, progression: { type: 'none', increment: 0, unit: 'lb' }, ...extra }) as Exercise;
const done = (id: string, dayId: string, week: number, endedAt: number, programId = 'p'): Workout => ({ ...base, id, programId, dayId, week, startedAt: endedAt - 3600_000, endedAt, activeMs: 3600_000 });

/** "strength a/b/c", 8 weeks, current since 1 November. */
function abc(extra: Partial<ClientRecords> = {}): ClientRecords {
  return {
    ...empty,
    programs: [program('p', { name: 'strength a/b/c', weeks: 8 })],
    states: [state('p', 'active', NOV1)],
    days: [day('A'), day('B'), day('C')],
    exercises: [exercise('ea', 'A'), exercise('eb', 'B'), exercise('ec', 'C')],
    ...extra,
  };
}

describe('lastWeekAdherence', () => {
  it('counts each planned day of a program week once, never more than planned', () => {
    // Mon A, Wed B, Fri A again: {A·w4, B·w4} → 2 of 3.
    const r = abc({ workouts: [done('1', 'A', 4, on(10, 30)), done('2', 'B', 4, on(11, 2)), done('3', 'A', 4, on(11, 4))] });
    expect(lastWeekAdherence(r, WED)).toEqual({ planned: 3, done: 2 });
    // Week 3's C on Sunday, then week 4's A and B: three different program days.
    const r2 = abc({ workouts: [done('1', 'C', 3, on(10, 29)), done('2', 'A', 4, on(10, 30)), done('3', 'B', 4, on(11, 2))] });
    expect(lastWeekAdherence(r2, WED)).toEqual({ planned: 3, done: 3 });
    // Two weeks' worth in one week is still 3 of 3.
    const r3 = abc({ workouts: ['A', 'B', 'C'].flatMap((d, i) => [done(`x${i}`, d, 4, on(10, 29 + i)), done(`y${i}`, d, 5, on(11, 2 + i))]) });
    expect(lastWeekAdherence(r3, WED)).toEqual({ planned: 3, done: 3 });
  });

  it('counts sets logged without a workout, and leaves out this week and the week before', () => {
    const log: SetLog = { ...base, id: 'l', programId: 'p', exerciseId: 'eb', setPlanId: 'eb:w4:s1', week: 4, date: on(11, 1), done: true };
    const r = abc({ logs: [log], workouts: [done('old', 'A', 3, on(10, 28)), done('now', 'C', 5, on(11, 7))] });
    expect(lastWeekAdherence(r, WED)).toEqual({ planned: 3, done: 1 });
  });

  it('skips a program made current partway through the week, a deleted one and days with nothing to do', () => {
    expect(lastWeekAdherence(abc({ states: [state('p', 'active', on(11, 1))] }), WED)).toBeUndefined();
    expect(lastWeekAdherence(abc({ programs: [program('p', { weeks: 8, deletedAt: 5 })] }), WED)).toBeUndefined();
    // B's only exercise was swapped out, C's deleted: only A is planned.
    const r = abc({ exercises: [exercise('ea', 'A'), exercise('eb', 'B', { replacedById: 'x' }), exercise('ec', 'C', { deletedAt: 3 })] });
    expect(lastWeekAdherence(r, WED)).toEqual({ planned: 1, done: 0 });
  });

  it('sums a strength and a cardio program', () => {
    const r = abc({
      programs: [program('p', { weeks: 8 }), program('run', { type: 'cardio', weeks: 4 })],
      states: [state('p', 'active', NOV1), state('run', 'active', NOV1)],
      days: [day('A'), day('B'), day('C'), day('R', 'run')],
      exercises: [exercise('ea', 'A'), exercise('eb', 'B'), exercise('ec', 'C'), exercise('er', 'R', {}, 'run')],
      workouts: [done('1', 'R', 2, on(11, 1), 'run'), done('2', 'A', 4, on(11, 2))],
    });
    expect(lastWeekAdherence(r, WED)).toEqual({ planned: 4, done: 2 });
  });

  it('never counts the hidden program of one-off workouts as a plan', () => {
    const r = abc({
      programs: [program('p', { weeks: 8 }), program(ONE_OFFS_ID, { weeks: 1 })],
      states: [state('p', 'active', NOV1), state(ONE_OFFS_ID, 'active', NOV1)],
      days: [day('A'), day('B'), day('C'), day('o1', ONE_OFFS_ID)],
      exercises: [exercise('ea', 'A'), exercise('eb', 'B'), exercise('ec', 'C'), exercise('eo', 'o1', {}, ONE_OFFS_ID)],
      workouts: [done('1', 'o1', 1, on(11, 1), ONE_OFFS_ID), done('2', 'A', 4, on(11, 2))],
    });
    expect(lastWeekAdherence(r, WED)).toEqual({ planned: 3, done: 1 });
  });

  it('keeps calendar weeks across a daylight-saving change', () => {
    // Sunday 1 Nov 2026 is the US fall-back day: the week of 1–7 Nov is an hour longer.
    const thu = new Date(2026, 10, 12, 12).getTime();
    const r = abc({ states: [state('p', 'active', on(9, 20))], workouts: [done('1', 'A', 1, on(10, 1, 0) + 1000), done('2', 'B', 1, on(10, 7, 23))] });
    expect(lastWeekAdherence(r, thu)).toEqual({ planned: 3, done: 2 });
  });
});

describe('flags', () => {
  it(`flags ${MISSED_DAYS} or more missed days, not one`, () => {
    const one = abc({ workouts: [done('1', 'A', 4, on(10, 30)), done('2', 'B', 4, on(11, 2))] });
    expect(flagsFor(one, WED).filter((f) => f.kind === 'missed')).toEqual([]);
    const two = abc({ workouts: [done('1', 'A', 4, on(10, 30))] });
    const [flag] = flagsFor(two, WED);
    expect(flag).toEqual({ kind: 'missed', missed: 2, planned: 3 });
    expect(flagText(flag!)).toBe('missed 2 days last week');
  });

  it(`flags a program within ${ENDING_WEEKS} week of its end with nothing queued`, () => {
    const upTo = (week: number) => abc({ workouts: [done('1', 'A', week, on(11, 7))] });
    expect(endingSoon(upTo(6))).toEqual([]);
    const [f7] = endingSoon(upTo(7));
    expect(f7).toEqual({ kind: 'ending', type: 'strength', name: 'strength a/b/c', weeksLeft: 1 });
    expect(flagText(f7!)).toBe('strength a/b/c ends in 1 week, nothing queued');
    expect(flagText(endingSoon(upTo(8))[0]!)).toBe('strength a/b/c is in its last week, nothing queued');
    // Queued next: nothing to do. Nothing logged: no idea where they are, so no flag.
    const queued = abc({ programs: [program('p', { name: 'x', weeks: 8 }), program('q')], states: [state('p', 'active', NOV1), { ...state('q', 'next', NOV1), after: 'p' }], workouts: upTo(8).workouts });
    expect(endingSoon(queued)).toEqual([]);
    // A warm-up alone isn't a week trained.
    const set = (type?: SetLog['type']): SetLog => ({ id: 'l', programId: 'p', exerciseId: 'ea', setPlanId: 's', week: 8, date: WED, done: true, createdAt: 1, updatedAt: 1, type });
    expect(endingSoon(abc({ logs: [set()] }))).toHaveLength(1);
    expect(endingSoon(abc({ logs: [set('warmup')] }))).toEqual([]);
    expect(endingSoon(abc())).toEqual([]);
  });

  it('passes stalled lifts (phase 21) through', () => {
    expect(flagsFor(abc(), WED, () => ['squat', 'bench']).filter((f) => f.kind === 'stalled')).toEqual([{ kind: 'stalled', exercises: ['squat', 'bench'] }]);
    expect(flagsFor(abc(), WED).filter((f) => f.kind === 'stalled')).toEqual([]);
    expect(flagText({ kind: 'stalled', exercises: ['squat', 'bench'] })).toBe('2 lifts stalled');
  });

  it('sorts by flags, then quietest, then name', () => {
    const row = (name: string, flags: number, lastTrained?: number) => ({ name, summary: { flags: Array.from({ length: flags }, () => ({ kind: 'stalled' as const, exercises: [] })), lastTrained } });
    const rows = [row('cal', 0, 5), row('ann', 1, 9), row('bea', 1, 2), row('dan', 0, 5), { name: 'eve' }];
    expect(sortNeedsAttention(rows).map((r) => r.name)).toEqual(['bea', 'ann', 'eve', 'cal', 'dan']);
  });
});

describe('notes to answer', () => {
  const note = (exerciseId: string, week: number, updatedAt: number, extra: Partial<ExerciseNote> = {}): ExerciseNote => ({ ...base, id: `${exerciseId}:w${week}:note`, programId: 'a', exerciseId, week, text: 'knee hurt', updatedAt, ...extra });
  const reply = (exerciseId: string, week: number, updatedAt: number, extra: Partial<NoteReply> = {}): NoteReply => ({ ...base, id: `${exerciseId}:w${week}:reply`, programId: 'a', exerciseId, week, text: 'go lighter', updatedAt, ...extra });
  const programs = [program('a'), program('gone', { deletedAt: 1 })];

  it(`counts the last ${NOTES_DAYS} days' notes with no reply, or changed since it`, () => {
    const notes = [
      note('sq', 1, at(1)), // no reply
      note('bp', 1, at(2)), // answered
      note('dl', 1, at(3)), // changed after the reply
      note('ohp', 1, at(4)), // reply deleted
      note('row', 1, at(NOTES_DAYS + 1)), // too old
      note('pu', 1, at(1), { deletedAt: at(1) }), // deleted
      note('ch', 1, at(1), { programId: 'gone' }), // its program is deleted
    ];
    const replies = [reply('bp', 1, at(1)), reply('dl', 1, at(4)), reply('ohp', 1, at(3), { deletedAt: at(3) })];
    expect(notesToAnswer(notes, replies, programs, NOW)).toBe(3);
  });

  it('shows as a flag on the card', () => {
    const r = { ...empty, programs, notes: [note('sq', 1, at(1)), note('bp', 1, at(1))], replies: [] };
    expect(flagsFor(r, NOW)).toEqual([{ kind: 'notes', count: 2 }]);
    expect(flagText({ kind: 'notes', count: 1 })).toBe('1 note to answer');
    expect(flagText({ kind: 'notes', count: 2 })).toBe('2 notes to answer');
    expect(flagsFor({ ...empty, programs }, NOW)).toEqual([]);
  });
});
