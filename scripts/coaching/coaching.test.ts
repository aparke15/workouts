import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { latestCheckIn, previousWeekKey, ratingsLine, weekStartKey } from '../../src/domain/checkIns';
import { flagText, notesToAnswer, summarizeClient, type ClientRecords } from '../../src/domain/clients';
import { assignTransition, entriesOf } from '../../src/domain/programState';
import type { CheckIn, Day, Exercise, ExerciseNote, NoteReply, Program, ProgramState, Workout } from '../../src/domain/types';

/*
 * Paired web examples for the native coaching port (ios/docs/trainer-client.md). The records
 * here are the synthetic fixture server's (ios/WorkoutKit/Sources/WorkoutSync/Coaching/
 * SyntheticCoaching.swift, CoachingFixtures) and the expected values are the ones
 * CoachingRuleTests.swift asserts on iPhone. The web domain computes them here, in the same
 * zone and at the same instant, so a rule change on either side fails one of the two.
 */

const ZONE = 'America/New_York';
/** Wednesday 2026-12-16 15:00 UTC. */
const NOW = 1_797_433_200_000;
const EARLY = 1_792_508_400_000;
const STATE_AT = 1_794_754_800_000;

let previousZone: string | undefined;
beforeAll(() => {
  previousZone = process.env.TZ;
  process.env.TZ = ZONE;
});
afterAll(() => {
  if (previousZone === undefined) delete process.env.TZ;
  else process.env.TZ = previousZone;
});

const program = (id: string, name: string, weeks: number, at: number): Program => ({ id, name, weeks, notes: '', isTemplate: false, type: 'strength', createdAt: at, updatedAt: at });
const state = (programId: string, status: ProgramState['status'], at: number): ProgramState => ({ id: programId, programId, status, createdAt: at, updatedAt: at });
const day = (id: string, programId: string, name: string, order: number, at: number): Day => ({ id, programId, name, order, type: 'strength', createdAt: at, updatedAt: at });
const exercise = (id: string, programId: string, dayId: string, name: string, at: number, startWeight?: number): Exercise => ({
  id,
  programId,
  dayId,
  name,
  metric: 'weight_reps',
  order: 0,
  repRange: '8-12',
  defaultSets: 2,
  restSeconds: 90,
  weekSetCounts: {},
  activeFromWeek: 1,
  progression: { type: 'none', increment: 0, unit: 'kg' },
  ...(startWeight === undefined ? {} : { startWeight }),
  createdAt: at,
  updatedAt: at,
});
const workout = (id: string, programId: string, dayId: string, week: number, ended: number): Workout => ({
  id,
  programId,
  dayId,
  week,
  startedAt: ended - 3_600_000,
  endedAt: ended,
  activeMs: 3_000_000,
  createdAt: ended,
  updatedAt: ended,
});

function sam(): ClientRecords & { notes: ExerciseNote[]; replies: NoteReply[] } {
  return {
    programs: [program('p-sam', 'Sam strength', 8, STATE_AT)],
    states: [state('p-sam', 'active', STATE_AT)],
    days: [day('d-sam-upper', 'p-sam', 'Upper', 0, STATE_AT), day('d-sam-lower', 'p-sam', 'Lower', 1, STATE_AT)],
    exercises: [exercise('e-sam-press', 'p-sam', 'd-sam-upper', 'Overhead press', STATE_AT, 40), exercise('e-sam-squat', 'p-sam', 'd-sam-lower', 'Back squat', STATE_AT, 80)],
    workouts: [
      workout('w-sam-1', 'p-sam', 'd-sam-upper', 4, 1_796_770_800_000),
      workout('w-sam-2', 'p-sam', 'd-sam-lower', 4, 1_796_943_600_000),
      workout('w-sam-3', 'p-sam', 'd-sam-upper', 5, 1_797_289_200_000),
    ],
    logs: [],
    notes: [
      {
        id: 'e-sam-press:w5:note',
        programId: 'p-sam',
        exerciseId: 'e-sam-press',
        week: 5,
        text: 'Left shoulder felt tight on the last set',
        createdAt: 1_797_289_200_000,
        updatedAt: 1_797_289_200_000,
      },
    ],
    replies: [],
  };
}

function riley(): ClientRecords {
  const names = ['Push', 'Pull', 'Legs'];
  return {
    programs: [program('p-riley', 'Riley base', 4, EARLY)],
    states: [state('p-riley', 'active', EARLY)],
    days: names.map((n, i) => day(`d-riley-${i}`, 'p-riley', n, i, EARLY)),
    exercises: names.map((n, i) => exercise(`e-riley-${i}`, 'p-riley', `d-riley-${i}`, `${n} lift`, EARLY)),
    workouts: [workout('w-riley-3', 'p-riley', 'd-riley-0', 3, 1_795_215_600_000), workout('w-riley-4', 'p-riley', 'd-riley-1', 4, 1_795_906_800_000)],
    logs: [],
  };
}

const swiftTests = readFileSync(join(__dirname, '../../ios/WorkoutKit/Tests/WorkoutKitTests/Coaching/CoachingRuleTests.swift'), 'utf8');

describe('native coaching pairs', () => {
  it('weeks run Sunday to Saturday in local time', () => {
    expect(weekStartKey(NOW)).toBe('2026-12-13');
    expect(previousWeekKey('2026-12-13')).toBe('2026-12-06');
    expect(weekStartKey(1_797_136_200_000)).toBe('2026-12-06');
    expect(previousWeekKey('2026-11-08')).toBe('2026-11-01');
  });

  it("Sam's card", () => {
    const s = summarizeClient(sam(), NOW);
    expect(s.weeks).toEqual([0, 0, 2, 1]);
    expect(s.lastTrained).toBe(new Date(2026, 11, 14).getTime());
    expect(s.lastWeek).toEqual({ planned: 2, done: 2 });
    expect(s.active).toEqual([{ name: 'Sam strength', type: 'strength' }]);
    expect(s.flags.map(flagText)).toEqual(['1 note to answer']);
    expect(swiftTests).toContain('XCTAssertEqual(summary.weeks, [0, 0, 2, 1])');
    expect(swiftTests).toContain('["1 note to answer"]');
  });

  it("Riley's card", () => {
    const s = summarizeClient(riley(), NOW);
    expect(s.weeks).toEqual([1, 0, 0, 0]);
    expect(s.lastWeek).toEqual({ planned: 3, done: 0 });
    expect(s.flags.map(flagText)).toEqual(['missed 3 days last week', 'Riley base is in its last week, nothing queued']);
    expect(swiftTests).toContain('XCTAssertEqual(summary.weeks, [1, 0, 0, 0])');
    expect(swiftTests).toContain('"Riley base is in its last week, nothing queued"');
  });

  it('a reply answers a note until the note changes', () => {
    const r = sam();
    const reply: NoteReply = { id: 'e-sam-press:w5:reply', programId: 'p-sam', exerciseId: 'e-sam-press', week: 5, text: 'Drop it 5%', createdAt: NOW, updatedAt: NOW };
    expect(notesToAnswer(r.notes, [reply], r.programs, NOW)).toBe(0);
    const edited = [{ ...r.notes[0]!, updatedAt: NOW + 1 }];
    expect(notesToAnswer(edited, [reply], r.programs, NOW + 1)).toBe(1);
    expect(notesToAnswer(edited, [reply], r.programs, NOW + 8 * 86_400_000)).toBe(0);
  });

  it('latest check-in and its line', () => {
    const c = (weekStart: string, at: number): CheckIn => ({ id: `checkin-${weekStart}`, weekStart, sleep: 4, soreness: 2, energy: 3, text: 'Felt strong', createdAt: at, updatedAt: at });
    const last = { ...c('2026-12-06', 1), sleep: 3 as const, soreness: 3 as const, energy: 3 as const, text: undefined };
    expect(latestCheckIn([last], NOW)).toEqual({ c: last, thisWeek: false });
    expect(latestCheckIn([last, c('2026-12-13', 2)], NOW)?.thisWeek).toBe(true);
    expect(ratingsLine(c('2026-12-13', 2))).toBe('sleep 4 · soreness 2 · energy 3');
  });

  it('assignment modes', () => {
    const copy = program('copy', 'Block', 6, NOW);
    const theirs = entriesOf([program('p-sam', 'Sam strength', 8, STATE_AT)], [state('p-sam', 'active', STATE_AT)]);
    const next = assignTransition(theirs, copy, 'next')!;
    expect(next.action.kind).toBe('queue');
    expect(next.result.writes).toEqual([{ programId: 'copy', state: { status: 'next', after: 'p-sam' } }]);
    const activate = assignTransition(theirs, copy, 'activate')!;
    expect(activate.result.writes).toEqual([
      { programId: 'p-sam', state: { status: 'inactive' } },
      { programId: 'copy', state: { status: 'active' } },
    ]);
    expect(assignTransition([], copy, 'next')!.action.kind).toBe('makeCurrent');
    expect(assignTransition(theirs, copy, 'inactive')).toBeUndefined();
    expect(swiftTests).toContain('[["p-sam", "inactive"], [copy.program["id"], "active"]]');
  });

  it('the library follows the shown role', () => {
    // Web wording (ProgramSheet, TagFilter); the Swift copy must say the same.
    const programs = readFileSync(join(__dirname, '../../src/ui/components/programs.tsx'), 'utf8');
    const place = 'the calendar, progress and your overview of this client';
    expect(programs).toContain(`"${place}"`);
    expect(programs).toContain('to keep them, end the program instead.');
    expect(programs).toContain('if (tags.length === 0 || isClientSpace(s)) return null;');
    expect(swiftTests).toContain(`will disappear from ${place}. to keep them, end the program instead.`);
    expect(swiftTests).toContain('XCTAssertFalse(CoachingPolicy.showsTagFilter(in: client))');
  });
});
