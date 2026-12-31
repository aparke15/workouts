import { describe, expect, it } from 'vitest';
import type { Day, Exercise, Program, SetLog, Workout } from './types';
import { BUILT_IN, findInLibrary, type Muscle } from './library';
import { buildHistories, csvCell, e1rm, muscleLastTrained, muscleWeek, newRecords, recordsOf, setsCsv, weekStart, weekStreak, weeklySummary, type StatsInput } from './stats';

const T0 = new Date(2026, 0, 6, 9).getTime(); // a Tuesday morning
const DAY = 86400_000;

const program = (id: string, extra: Partial<Program> = {}): Program => ({
  id,
  name: `program ${id}`,
  weeks: 4,
  notes: '',
  isTemplate: false,
  createdAt: 0,
  updatedAt: 0,
  ...extra,
});
const day = (id: string, programId: string): Day => ({ id, programId, name: `day ${id}`, order: 0, type: 'strength', createdAt: 0, updatedAt: 0 });
const exercise = (id: string, programId: string, name: string, extra: Partial<Exercise> = {}): Exercise => ({
  id,
  programId,
  dayId: `d-${programId}`,
  name,
  order: 0,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  progression: { type: 'none', increment: 5, unit: 'lb' },
  restSeconds: 90,
  weekSetCounts: {},
  activeFromWeek: 1,
  createdAt: 0,
  updatedAt: 0,
  ...extra,
});
let seq = 0;
const log = (exerciseId: string, programId: string, week: number, date: number, v: { w?: number; r?: number; t?: number; done?: boolean; type?: SetLog['type'] }): SetLog => ({
  id: `l${++seq}`,
  programId,
  exerciseId,
  setPlanId: `p${seq}`,
  week,
  date,
  actualWeight: v.w,
  actualReps: v.r,
  actualTime: v.t,
  done: v.done ?? true,
  ...(v.type && { type: v.type }),
  createdAt: date,
  updatedAt: date,
});
const workout = (endedAt: number, extra: Partial<Workout> = {}): Workout => ({
  id: `w${++seq}`,
  programId: 'a',
  dayId: 'd-a',
  week: 1,
  startedAt: endedAt - 3600_000,
  endedAt,
  activeMs: 3000_000,
  createdAt: endedAt,
  updatedAt: endedAt,
  ...extra,
});

function input(extra: Partial<StatsInput> = {}): StatsInput {
  return {
    programs: [program('a', { endedAt: 1 }), program('b')],
    days: [day('d-a', 'a'), day('d-b', 'b')],
    exercises: [exercise('sq-a', 'a', 'Back Squat'), exercise('sq-b', 'b', ' back  squat ', { updatedAt: 5 })],
    logs: [
      log('sq-a', 'a', 1, T0, { w: 100, r: 10 }),
      log('sq-a', 'a', 1, T0 + 60_000, { w: 105, r: 8 }),
      log('sq-a', 'a', 1, T0 + 120_000, { done: false }),
      log('sq-a', 'a', 2, T0 + 7 * DAY, { w: 110, r: 8 }),
      log('sq-b', 'b', 1, T0 + 30 * DAY, { w: 120, r: 5 }),
    ],
    workouts: [],
    ...extra,
  };
}

describe('e1rm', () => {
  it('uses Epley, a single is its own max, and high reps give none', () => {
    expect(e1rm(100, 1)).toBe(100);
    expect(e1rm(100, 10)).toBeCloseTo(133.33, 1);
    expect(e1rm(100, 13)).toBeUndefined();
    expect(e1rm(0, 5)).toBeUndefined();
  });
});

describe('buildHistories', () => {
  it('joins the same exercise across programs by name, one session per week', () => {
    const h = buildHistories(input()).get('back squat')!;
    expect(h.name).toBe('back  squat');
    expect(h.sessions.map((s) => [s.programId, s.week, s.sets.length])).toEqual([
      ['a', 1, 2],
      ['a', 2, 1],
      ['b', 1, 1],
    ]);
    expect(h.sessions[0]!.top).toEqual({ weight: 105, reps: 8 });
    expect(h.sessions[0]!.best1rm).toBeCloseTo(133.3, 1);
    expect(h.sessions[0]!.volume).toBe(1840);
  });

  it('files aliases under the library name, but not variations or a different metric', () => {
    const i = input();
    i.exercises[1] = exercise('sq-b', 'b', 'Barbell Squat', { updatedAt: 5 });
    i.exercises.push(
      exercise('calf', 'b', 'calf raise'),
      exercise('seated', 'b', 'seated calf raise'),
      exercise('sit', 'b', 'Crunch', { metric: 'reps_only' }), // "crunches" is timed
    );
    i.logs.push(log('calf', 'b', 1, T0, { w: 50, r: 10 }), log('seated', 'b', 1, T0, { w: 40, r: 10 }), log('sit', 'b', 1, T0, { r: 20 }));
    const all = buildHistories(i);
    expect(all.get('back squat')!.name).toBe('Barbell Squat');
    expect(all.get('back squat')!.sessions).toHaveLength(3);
    expect(all.get('calf raise')!.sessions).toHaveLength(1);
    expect(all.get('seated calf raise')!.sessions).toHaveLength(1);
    expect(all.get('crunch')!.metric).toBe('reps_only');
    expect(all.has('crunches')).toBe(false);
  });

  it('converts weights into the unit of the latest use', () => {
    const i = input();
    i.exercises[1] = exercise('sq-b', 'b', 'back squat', { updatedAt: 5, progression: { type: 'none', increment: 2.5, unit: 'kg' } });
    const h = buildHistories(i).get('back squat')!;
    expect(h.unit).toBe('kg');
    expect(h.sessions[0]!.top!.weight).toBeCloseTo(47.6, 1);
    expect(h.sessions[2]!.top!.weight).toBe(120);
  });

  it('leaves out templates, deleted programs and deleted logs', () => {
    const i = input({ programs: [program('a', { isTemplate: true }), program('b', { deletedAt: 3 })] });
    expect(buildHistories(i).size).toBe(0);
    const j = input();
    j.logs = j.logs.map((l) => ({ ...l, deletedAt: 9 }));
    expect(buildHistories(j).size).toBe(0);
  });
});

describe('records', () => {
  it('finds the bests across sessions', () => {
    const r = recordsOf(buildHistories(input()).get('back squat')!);
    expect(r.heaviest).toMatchObject({ weight: 120, reps: 5 });
    expect(r.best1rm!.value).toBeCloseTo(140, 0);
    expect(r.mostReps!.reps).toBe(10);
  });

  it('flags a set that beats them, but never the very first', () => {
    const r = recordsOf(buildHistories(input()).get('back squat')!);
    expect(newRecords('weight_reps', r, { weight: 125, reps: 1 })).toEqual(['heaviest']);
    expect(newRecords('weight_reps', r, { weight: 115, reps: 12 })).toEqual(['best1rm']);
    expect(newRecords('weight_reps', r, { weight: 100, reps: 5 })).toEqual([]);
    expect(newRecords('weight_reps', {}, { weight: 500, reps: 5 })).toEqual([]);
    // A jump or throw: more reps isn't a record, by itself or as a 1RM. More weight or time is.
    expect(newRecords('reps_only', { mostReps: { reps: 3, date: 0 } }, { reps: 10 }, true)).toEqual([]);
    expect(newRecords('weight_reps', r, { weight: 115, reps: 12 }, true)).toEqual([]);
    expect(newRecords('weight_reps', r, { weight: 125, reps: 1 }, true)).toEqual(['heaviest']);
    expect(newRecords('time', { longest: { seconds: 30, date: 0 } }, { time: 45 }, true)).toEqual(['longest']);
    expect(newRecords('time', { longest: { seconds: 30, date: 0 } }, { time: 45 })).toEqual(['longest']);
    expect(newRecords('reps_only', { mostReps: { reps: 12, date: 0 } }, { reps: 15 })).toEqual(['mostReps']);
    // Interval sets: more rounds (then extra reps), or a better lowest round for tabata.
    const amrap = { mostRounds: { rounds: 5, reps: 3, date: 0 } };
    expect(newRecords('interval', amrap, { rounds: 5, reps: 4 })).toEqual(['mostRounds']);
    expect(newRecords('interval', amrap, { rounds: 6, reps: 0 })).toEqual(['mostRounds']);
    expect(newRecords('interval', amrap, { rounds: 5, reps: 3 })).toEqual([]);
    expect(newRecords('interval', { mostReps: { reps: 12, date: 0 } }, { reps: 13 })).toEqual(['mostReps']);
  });

  it("keeps an AMRAP's extra reps with its rounds", () => {
    const ex = exercise('am', 'b', 'friday amrap', { metric: 'interval', timer: { blocks: [{ kind: 'amrap', time: 600 }], repeat: 1, restBetween: 0 } });
    const logs = [
      { ...log('am', 'b', 1, T0, { r: 9 }), actualRounds: 4 },
      { ...log('am', 'b', 2, T0 + 7 * DAY, { r: 2 }), actualRounds: 5 },
    ];
    const h = buildHistories(input({ exercises: [ex], logs })).get('friday amrap')!;
    expect(h.sessions.map((s) => [s.mostRounds, s.mostReps])).toEqual([
      [{ rounds: 4, reps: 9 }, undefined],
      [{ rounds: 5, reps: 2 }, undefined],
    ]);
    expect(recordsOf(h).mostRounds).toEqual({ rounds: 5, reps: 2, date: T0 + 7 * DAY });
  });
});

describe('weeks', () => {
  it('starts weeks on Sunday at local midnight', () => {
    const s = new Date(weekStart(T0));
    expect([s.getDay(), s.getHours(), s.getDate()]).toEqual([0, 0, 4]);
  });

  it('sums workouts, sets and time per week, oldest first', () => {
    const i = input({ workouts: [workout(T0), workout(T0 + DAY), workout(T0 + 7 * DAY, { deletedAt: 1 })] });
    const weeks = weeklySummary(i, 3, T0 + 7 * DAY);
    expect(weeks.map((w) => [w.workouts, w.sets])).toEqual([
      [0, 0],
      [2, 2],
      [0, 1],
    ]);
    expect(weeks[1]!.activeMs).toBe(6000_000);
  });

  it('counts a streak of weeks, not broken by an empty week in progress', () => {
    const ws = [workout(T0 - 14 * DAY), workout(T0 - 7 * DAY), workout(T0)];
    expect(weekStreak(ws, T0)).toBe(3);
    expect(weekStreak(ws, T0 + 7 * DAY)).toBe(3);
    expect(weekStreak(ws, T0 + 14 * DAY)).toBe(0);
    expect(weekStreak([], T0)).toBe(0);
  });
});

describe('csv', () => {
  it('quotes what needs quoting and defuses spreadsheet formulas', () => {
    expect(csvCell('plain')).toBe('plain');
    expect(csvCell('a, b')).toBe('"a, b"');
    expect(csvCell('say "hi"')).toBe('"say ""hi"""');
    expect(csvCell('=HYPERLINK("x")')).toBe(`"'=HYPERLINK(""x"")"`);
    expect(csvCell('-cmd')).toBe("'-cmd");
    expect(csvCell(-5)).toBe('-5');
    expect(csvCell(undefined)).toBe('');
  });

  it('writes one row per logged set, skips included', () => {
    const lines = setsCsv(input()).trim().split('\r\n');
    expect(lines[0]).toBe('date,time,program,week,day,exercise,weight,unit,reps,seconds,rounds,skipped,note,type');
    expect(lines).toHaveLength(6);
    expect(lines[1]).toBe('2026-01-06,09:00,program a,1,day d-a,Back Squat,100,lb,10,,,,,');
    expect(lines[3]).toMatch(/,Back Squat,,,,,,yes,,$/);
  });
});

describe('muscleWeek', () => {
  it('counts sets for each main muscle in full and the others as half, this week only', () => {
    const i = input();
    i.exercises.push(exercise('curl', 'b', 'Bicep  Curl'), exercise('odd', 'b', 'my odd lift'), exercise('jj', 'b', 'jumping jacks', { metric: 'time' }));
    const wk = weekStart(T0);
    i.logs.push(
      log('curl', 'b', 1, T0, { w: 20, r: 10 }),
      log('curl', 'b', 1, T0 + DAY, { w: 20, r: 10 }),
      log('odd', 'b', 1, T0, { w: 5, r: 5 }),
      log('jj', 'b', 1, T0, { t: 60 }),
      log('curl', 'b', 1, T0 - 7 * DAY, { w: 20, r: 10 }), // last week
    );
    const m = muscleWeek(i, (n) => findInLibrary(n, BUILT_IN), wk);
    const noMuscles = muscleWeek(i, (n) => (n === 'my odd lift' ? { name: n, metric: 'weight_reps', muscles: [], equipment: [] } : findInLibrary(n, BUILT_IN)), wk);
    expect(noMuscles.unknown).toEqual(m.unknown);
    // back squat: two done sets (the third isn't done); curl: two; odd lift: one; jumping jacks: one
    expect(m.sets).toBe(6);
    expect(m.exercises).toBe(4);
    const of = (muscle: string) => m.muscles.find((x) => x.muscle === muscle);
    expect(of('quads')).toMatchObject({ sets: 2, exercises: ['Back Squat'] });
    expect(of('glutes')!.sets).toBe(2); // a main muscle of the squat too
    expect(of('adductors')!.sets).toBe(1);
    expect(of('biceps')).toMatchObject({ sets: 2, exercises: ['Bicep Curl'] });
    expect(of('forearms')!.sets).toBe(1);
    expect(of('cardio')).toBeUndefined();
    expect(m.muscles[0]!.muscle).toBe('biceps'); // ties: alphabetical
    expect(m.unknown).toEqual({ sets: 1, names: ['my odd lift'] });
  });

  it('counts undivided shoulders for all three delts, each once', () => {
    const of = (muscles: Muscle[], mains = 1) => {
      const i = { logs: [log('p', 'a', 1, T0, { w: 20, r: 8 })], exercises: [exercise('p', 'a', 'odd press')] };
      const m = muscleWeek(i, (name) => ({ name, metric: 'weight_reps', muscles, mains, equipment: [] }), weekStart(T0));
      return Object.fromEntries(m.muscles.map((x) => [x.muscle, x.sets]));
    };
    expect(of(['shoulders', 'triceps'])).toEqual({ 'front delts': 1, 'side delts': 1, 'rear delts': 1, triceps: 0.5 });
    // Full credit wins over half, and neither adds to the other.
    expect(of(['side delts', 'shoulders'])).toEqual({ 'front delts': 0.5, 'side delts': 1, 'rear delts': 0.5 });
    expect(of(['shoulders', 'side delts'], 2)).toEqual({ 'front delts': 1, 'side delts': 1, 'rear delts': 1 });
  });

  it('counts a jump as half a set for every muscle it works, and still as trained', () => {
    const i: StatsInput = {
      programs: [program('a')],
      days: [day('d-a', 'a')],
      exercises: [exercise('dj', 'a', 'depth jump', { metric: 'reps_only' }), exercise('sq', 'a', 'back squat')],
      logs: [log('dj', 'a', 1, T0, { r: 3 }), log('dj', 'a', 1, T0 + 60_000, { r: 3 }), log('sq', 'a', 1, T0, { w: 100, r: 8 })],
      workouts: [],
    };
    const find = (name: string) => findInLibrary(name, BUILT_IN);
    const sets = Object.fromEntries(muscleWeek(i, find, weekStart(T0)).muscles.map((m) => [m.muscle, m.sets]));
    expect(sets).toMatchObject({ quads: 2, glutes: 2, calves: 1 });
    expect(muscleLastTrained(i, find).get('calves')).toBe(T0 + 60_000);
  });

  it('gives stretches no muscle sets and never lists them as unknown, while sets, exercises and weekly summary still count them', () => {
    const wk = weekStart(T0);
    const stretchLib = (name: string) =>
      name === 'hip stretch'
        ? { name, metric: 'time' as const, muscles: ['glutes' as const, 'hamstrings' as const], equipment: ['bodyweight' as const], stretch: true }
        : name === 'custom move'
          ? { name, metric: 'weight_reps' as const, muscles: ['glutes' as const], equipment: [] }
          : findInLibrary(name, BUILT_IN);
    const i: StatsInput = {
      programs: [program('a')],
      days: [day('d-a', 'a')],
      exercises: [
        exercise('sq', 'a', 'Back Squat'),
        exercise('st', 'a', 'hip stretch', { metric: 'time' }),
        exercise('sh', 'a', 'custom move'),
      ],
      logs: [
        log('sq', 'a', 1, T0, { w: 100, r: 8 }),
        log('st', 'a', 1, T0 + 60_000, { t: 45 }),
        log('st', 'a', 1, T0 + 120_000, { t: 45 }),
        log('sh', 'a', 1, T0 + 180_000, { w: 50, r: 10 }),
      ],
      workouts: [],
    };
    const m = muscleWeek(i, stretchLib, wk);
    expect(m.sets).toBe(4);
    expect(m.exercises).toBe(3);
    expect(m.stretches).toBe(2);
    expect(m.unknown).toEqual({ sets: 0, names: [] });
    // Glutes gets 1 from back squat + 1 from the unmarked custom move, 0 from the 2 stretch sets.
    expect(m.muscles.find((x) => x.muscle === 'glutes')).toEqual({ muscle: 'glutes', sets: 2, exercises: ['Back Squat', 'custom move'] });
    expect(m.muscles.find((x) => x.muscle === 'hamstrings')).toBeUndefined();
    expect(weeklySummary(i, 1, T0)[0]!.sets).toBe(4);
  });
});

describe('muscleLastTrained', () => {
  it('finds the latest counted set per muscle across all weeks, including helping muscles', () => {
    const older = T0 - 14 * DAY;
    const recent = T0 - 2 * DAY;
    const exercises = [
      exercise('bp', 'a', 'Bench Press'),
      exercise('tri', 'a', 'Tricep Pushdown'),
      exercise('sq', 'b', 'Back Squat'),
    ];
    // Out-of-order dates: older after recent must not overwrite.
    const logs = [
      log('bp', 'a', 1, recent, { w: 135, r: 8 }),
      log('bp', 'a', 1, older, { w: 125, r: 8 }),
      log('tri', 'a', 1, older, { w: 50, r: 12 }),
      log('sq', 'b', 1, older, { w: 185, r: 5 }),
    ];
    const last = muscleLastTrained({ exercises, logs }, (n) => findInLibrary(n, BUILT_IN));
    expect(last.get('chest')).toBe(recent);
    // Helping muscles of bench press (triceps, front delts) count as trained too.
    expect(last.get('triceps')).toBe(recent);
    expect(last.get('front delts')).toBe(recent);
    expect(last.get('quads')).toBe(older);
    expect(last.get('glutes')).toBe(older);
    expect(last.get('adductors')).toBe(older);
    // A muscle never trained is absent.
    expect(last.has('calves')).toBe(false);
    expect(last.has('biceps')).toBe(false);
  });

  it('ignores warm-ups, stretches, cardio, deleted and skipped sets, and unknown exercises', () => {
    const earlier = T0 - 5 * DAY;
    const exercises = [
      exercise('bp', 'a', 'Bench Press'),
      exercise('st', 'a', 'pigeon stretch', { metric: 'time' }),
      exercise('bike', 'a', 'stationary bike', { metric: 'time' }),
      exercise('jr', 'a', 'jump rope', { metric: 'time' }),
      exercise('odd', 'a', 'my weird lift'),
      exercise('empty', 'a', 'no muscles entry'),
    ];
    const logs = [
      log('bp', 'a', 1, earlier, { w: 135, r: 8 }),
      // Newer sets that must NOT count or advance the date:
      log('bp', 'a', 1, T0, { w: 95, r: 10, type: 'warmup' }),
      log('bp', 'a', 1, T0, { w: 135, r: 8, done: false }),
      { ...log('bp', 'a', 1, T0, { w: 135, r: 8 }), deletedAt: T0 + 1000 },
      log('st', 'a', 1, T0, { t: 60 }),
      log('bike', 'a', 1, T0, { t: 1200 }),
      log('jr', 'a', 1, T0, { t: 120 }),
      log('odd', 'a', 1, T0, { w: 50, r: 10 }),
      log('empty', 'a', 1, T0, { w: 50, r: 10 }),
    ];
    const find = (name: string) => (name === 'no muscles entry' ? { name, metric: 'weight_reps' as const, muscles: [], equipment: [] } : findInLibrary(name, BUILT_IN));
    const last = muscleLastTrained({ exercises, logs }, find);
    expect(last.get('chest')).toBe(earlier);
    expect(last.get('triceps')).toBe(earlier);
    expect(last.get('front delts')).toBe(earlier);
    // Stretch didn't train glutes; cardio-only stationary bike trained nothing; jump rope has calves as a helping muscle.
    expect(last.has('glutes')).toBe(false);
    expect(last.get('calves')).toBe(T0);
    expect([...last.keys()].sort()).toEqual(['calves', 'chest', 'front delts', 'triceps']);
  });

  it('counts undivided shoulders for all three delts', () => {
    const exercises = [exercise('p', 'a', 'odd press')];
    const logs = [log('p', 'a', 1, T0, { w: 40, r: 10 })];
    const last = muscleLastTrained({ exercises, logs }, (name) => ({ name, metric: 'weight_reps', muscles: ['shoulders'], equipment: [] }));
    expect(last.get('front delts')).toBe(T0);
    expect(last.get('side delts')).toBe(T0);
    expect(last.get('rear delts')).toBe(T0);
    expect(last.size).toBe(3);
  });

  it('looks up each exercise name in the library once across many sets', () => {
    const exercises = [exercise('bp', 'a', 'Bench Press'), exercise('sq', 'a', 'Back Squat')];
    const logs = [
      ...Array.from({ length: 10 }, (_, k) => log('bp', 'a', 1, T0 - k * DAY, { w: 135, r: 8 })),
      ...Array.from({ length: 5 }, (_, k) => log('sq', 'a', 1, T0 - k * DAY, { w: 185, r: 5 })),
    ];
    let calls = 0;
    const find = (n: string) => {
      calls++;
      return findInLibrary(n, BUILT_IN);
    };
    const last = muscleLastTrained({ exercises, logs }, find);
    expect(calls).toBe(2);
    expect(last.get('chest')).toBe(T0);
    expect(last.get('quads')).toBe(T0);
  });
});

describe('set types', () => {
  /** Worked example 1: a warm-up, then two sets at the top of the range. */
  const typed = (logs: SetLog[]) => input({ exercises: [exercise('sq-a', 'a', 'Back Squat')], logs });
  const week1 = () => [log('sq-a', 'a', 1, T0, { w: 60, r: 8, type: 'warmup' }), log('sq-a', 'a', 1, T0 + 60_000, { w: 100, r: 12 }), log('sq-a', 'a', 1, T0 + 120_000, { w: 100, r: 12 })];

  it("leaves warm-ups out of a session's top set and volume, but lists them", () => {
    const s = buildHistories(typed(week1())).get('back squat')!.sessions[0]!;
    expect(s.sets).toHaveLength(3);
    expect(s.sets[0]!.type).toBe('warmup');
    expect(s.top).toEqual({ weight: 100, reps: 12 });
    expect(s.volume).toBe(2400);
  });

  it('leaves warm-ups out of the estimated 1RM, most reps, longest and records', () => {
    const logs = [log('sq-a', 'a', 1, T0, { w: 200, r: 3, t: 99, type: 'warmup' }), log('sq-a', 'a', 1, T0 + 60_000, { w: 100, r: 5 })];
    const s = buildHistories(typed(logs)).get('back squat')!.sessions[0]!;
    expect([s.top, s.best1rm, s.mostReps, s.longest]).toEqual([{ weight: 100, reps: 5 }, 116.7, 5, undefined]);
  });

  it('keeps a warm-up-only session, with no top set and no records', () => {
    const h = buildHistories(typed([log('sq-a', 'a', 1, T0, { w: 60, r: 8, type: 'warmup' })])).get('back squat')!;
    expect(h.sessions).toHaveLength(1);
    expect(h.sessions[0]!.top).toBeUndefined();
    expect(recordsOf(h)).toEqual({});
  });

  it('counts drop, failure and AMRAP sets as work', () => {
    const logs = [log('sq-a', 'a', 1, T0, { w: 100, r: 12, type: 'amrap' }), log('sq-a', 'a', 1, T0 + 1, { w: 90, r: 6, type: 'failure' }), log('sq-a', 'a', 1, T0 + 2, { w: 80, r: 10, type: 'drop' })];
    expect(buildHistories(typed(logs)).get('back squat')!.sessions[0]!.volume).toBe(100 * 12 + 90 * 6 + 80 * 10);
  });

  it('gives a warm-up no new records, and a failure set its records (worked example 6)', () => {
    const before = { best1rm: { value: 140, date: 0 }, heaviest: { weight: 200, reps: 1, date: 0 } };
    expect(newRecords('weight_reps', before, { weight: 135, reps: 3, type: 'warmup' })).toEqual([]);
    expect(newRecords('weight_reps', before, { weight: 125, reps: 6, type: 'failure' })).toEqual(['best1rm']);
  });

  it('leaves warm-ups out of the weekly sets and sets per muscle', () => {
    const i = typed(week1());
    expect(weeklySummary(i, 1, T0).map((w) => w.sets)).toEqual([2]);
    const m = muscleWeek(i, (n) => findInLibrary(n, BUILT_IN), weekStart(T0));
    expect(m.sets).toBe(2);
    expect(m.muscles.find((x) => x.muscle === 'quads')!.sets).toBe(2);
  });

  it("writes each set's type in the CSV's last column, empty for normal and skipped sets", () => {
    const logs = [...week1(), log('sq-a', 'a', 1, T0 + 180_000, { w: 80, r: 9, type: 'drop' }), log('sq-a', 'a', 1, T0 + 240_000, { done: false })];
    const rows = setsCsv(typed(logs)).trim().split('\r\n').slice(1).map((r) => r.split(',').at(-1));
    expect(rows).toEqual(['warm-up', '', '', 'drop', '']);
  });
});
