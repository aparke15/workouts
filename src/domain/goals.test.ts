import { describe, expect, it } from 'vitest';
import { actualsFor, generatePlans, effectiveGoal, goalResult, goalValues, hitGoal, matchesGoal, setStatus, type PlanDraft } from './goals';
import { single, type IntervalTimer } from './intervals';
import { parseRepRange } from './repRange';
import type { Exercise, SetLog, SetPlan } from './types';

const T = 1;

function exercise(over: Partial<Exercise> = {}): Exercise {
  return {
    id: 'ex',
    programId: 'p',
    dayId: 'd',
    createdAt: T,
    updatedAt: T,
    name: 'squat',
    order: 0,
    metric: 'weight_reps',
    repRange: '8-12',
    defaultSets: 3,
    startWeight: 65,
    progression: { type: 'double_progression', increment: 5, unit: 'lb' },
    restSeconds: 90,
    weekSetCounts: {},
    activeFromWeek: 1,
    ...over,
  };
}

/** Turns drafts into stored plans so we can iterate generate → store → generate. */
function materialize(drafts: PlanDraft[]): SetPlan[] {
  return drafts.map((d) => ({
    id: `w${d.week}s${d.setNumber}`,
    programId: 'p',
    exerciseId: 'ex',
    createdAt: T,
    updatedAt: T,
    ...d,
  }));
}

function apply(plans: SetPlan[], r: ReturnType<typeof generatePlans>): SetPlan[] {
  const removed = new Set(r.remove);
  const updated = new Map(r.update.map((u) => [u.id, u.goals]));
  return [
    ...plans.filter((p) => !removed.has(p.id)).map((p) => ({ ...p, ...(updated.get(p.id) ?? {}) })),
    ...materialize(r.create),
  ];
}

function log(plan: SetPlan, reps: number, weight = plan.goalWeight, done = true): SetLog {
  return {
    id: `log-${plan.id}`,
    programId: 'p',
    exerciseId: 'ex',
    setPlanId: plan.id,
    week: plan.week,
    date: T,
    createdAt: T,
    updatedAt: T,
    actualReps: reps,
    actualWeight: weight,
    done,
  };
}

const weightsByWeek = (plans: SetPlan[]) => {
  const out: Record<number, (number | undefined)[]> = {};
  for (const p of [...plans].sort((a, b) => a.week - b.week || a.setNumber - b.setNumber)) {
    (out[p.week] ??= []).push(effectiveGoal(p).weight);
  }
  return out;
};

function run(ex: Exercise, plans: SetPlan[], logs: SetLog[], frozen: number[] = [], weeks = 4, currentWeek = Math.max(0, ...frozen) + 1) {
  return apply(plans, generatePlans({ exercise: ex, programWeeks: weeks, plans, logs, frozenWeeks: new Set(frozen), currentWeek }));
}

describe('parseRepRange', () => {
  it('parses rep and time ranges', () => {
    expect(parseRepRange('8-12')).toEqual({ min: 8, max: 12, kind: 'reps' });
    expect(parseRepRange('10')).toEqual({ min: 10, max: 10, kind: 'reps' });
    expect(parseRepRange('30s-45s')).toEqual({ min: 30, max: 45, kind: 'seconds' });
    expect(parseRepRange('30-45s')).toEqual({ min: 30, max: 45, kind: 'seconds' });
    expect(parseRepRange('20m-30m')).toEqual({ min: 1200, max: 1800, kind: 'seconds' });
  });
  it('rejects junk', () => {
    expect(parseRepRange('')).toBeNull();
    expect(parseRepRange('12-8')).toBeNull();
    expect(parseRepRange('lots')).toBeNull();
  });
});

describe('generatePlans', () => {
  it('creates defaultSets per week with goal reps at the top of the range', () => {
    const plans = run(exercise(), [], []);
    expect(plans).toHaveLength(12);
    expect(plans.every((p) => p.goalReps === 12)).toBe(true);
    expect(weightsByWeek(plans)[1]).toEqual([65, 65, 65]);
  });

  it('double progression repeats the weight until every set hits the top of the range', () => {
    const ex = exercise();
    let plans = run(ex, [], []);
    expect(weightsByWeek(plans)[2]).toEqual([65, 65, 65]);

    const w1 = plans.filter((p) => p.week === 1);
    // missed one set: repeat
    const partial = [log(w1[0]!, 12), log(w1[1]!, 12), log(w1[2]!, 10)];
    plans = run(ex, plans, partial, [1]);
    expect(weightsByWeek(plans)[2]).toEqual([65, 65, 65]);

    // all sets at 12: bump
    const all = w1.map((p) => log(p, 12));
    plans = run(ex, plans, all, [1]);
    expect(weightsByWeek(plans)[2]).toEqual([70, 70, 70]);
    expect(weightsByWeek(plans)[4]).toEqual([70, 70, 70]);
  });

  it('a skipped set blocks double progression', () => {
    const ex = exercise();
    let plans = run(ex, [], []);
    const w1 = plans.filter((p) => p.week === 1);
    plans = run(ex, plans, [log(w1[0]!, 12), log(w1[1]!, 12), log(w1[2]!, 12, 65, false)], [1]);
    expect(weightsByWeek(plans)[2]).toEqual([65, 65, 65]);
  });

  it('fixed increment adds every week', () => {
    const plans = run(exercise({ progression: { type: 'fixed_increment', increment: 2.5, unit: 'kg' } }), [], []);
    expect(weightsByWeek(plans)).toEqual({ 1: [65, 65, 65], 2: [67.5, 67.5, 67.5], 3: [70, 70, 70], 4: [72.5, 72.5, 72.5] });
  });

  it('a "this week only" override does not carry forward', () => {
    const ex = exercise({ progression: { type: 'fixed_increment', increment: 5, unit: 'lb' } });
    let plans = run(ex, [], []);
    plans = plans.map((p) => (p.week === 2 && p.setNumber === 1 ? { ...p, override: { weight: 40, propagate: false } } : p));
    plans = run(ex, plans, []);
    expect(weightsByWeek(plans)[2]).toEqual([40, 70, 70]);
    expect(weightsByWeek(plans)[3]).toEqual([75, 75, 75]);
  });

  it('a "this week + future" override becomes the new base for progression', () => {
    const ex = exercise({ progression: { type: 'fixed_increment', increment: 5, unit: 'lb' } });
    let plans = run(ex, [], []);
    plans = plans.map((p) => (p.week === 2 && p.setNumber === 1 ? { ...p, override: { weight: 100, propagate: true } } : p));
    plans = run(ex, plans, []);
    expect(weightsByWeek(plans)[2]).toEqual([100, 70, 70]);
    expect(weightsByWeek(plans)[3]).toEqual([105, 75, 75]);
    expect(weightsByWeek(plans)[4]).toEqual([110, 80, 80]);
  });

  it('never changes frozen weeks when defaults change', () => {
    const ex = exercise();
    let plans = run(ex, [], []);
    const w1 = plans.filter((p) => p.week === 1);
    const logs = w1.map((p) => log(p, 12));
    plans = run(ex, plans, logs, [1]);
    const changed = { ...ex, defaultSets: 4, repRange: '6-8' };
    plans = run(changed, plans, logs, [1]);
    const week1 = plans.filter((p) => p.week === 1);
    expect(week1).toHaveLength(3);
    expect(week1.every((p) => p.goalReps === 12)).toBe(true);
    const week2 = plans.filter((p) => p.week === 2);
    expect(week2).toHaveLength(4);
    expect(week2.every((p) => p.goalReps === 8 && p.goalWeight === 70)).toBe(true);
  });

  it('a set added mid-workout appears in a logged current week without changing logged goals', () => {
    const ex = exercise();
    let plans = run(ex, [], []);
    const w1 = plans.filter((p) => p.week === 1);
    const logs = [log(w1[0]!, 12)];
    plans = run({ ...ex, weekSetCounts: { 1: 4 } }, plans, logs, [1], 4, 1);
    expect(weightsByWeek(plans)[1]).toEqual([65, 65, 65, 65]);
    // and removing sets never removes a logged one
    plans = run({ ...ex, weekSetCounts: { 1: 0 } }, plans, logs, [1], 4, 1);
    expect(plans.filter((p) => p.week === 1).map((p) => p.id)).toEqual([w1[0]!.id]);
  });

  it('past weeks never follow set-count changes', () => {
    const ex = exercise();
    let plans = run(ex, [], []);
    plans = run({ ...ex, defaultSets: 5 }, plans, [], [1], 4, 2);
    expect(weightsByWeek(plans)[1]).toHaveLength(3);
    expect(weightsByWeek(plans)[2]).toHaveLength(5);
  });

  it('respects per-week set counts and new sets inherit the previous set', () => {
    const ex = exercise({ weekSetCounts: { 2: 4, 3: 2 }, progression: { type: 'none', increment: 0, unit: 'lb' } });
    const plans = run(ex, [], []);
    expect(weightsByWeek(plans)).toEqual({ 1: [65, 65, 65], 2: [65, 65, 65, 65], 3: [65, 65], 4: [65, 65, 65] });
  });

  it('removes plans outside the active window but keeps frozen ones', () => {
    const ex = exercise();
    let plans = run(ex, [], []);
    plans = run({ ...ex, activeUntilWeek: 2 }, plans, [], [1]);
    expect(Object.keys(weightsByWeek(plans))).toEqual(['1', '2']);
    plans = run({ ...ex, activeUntilWeek: 0 }, plans, [], [1]);
    expect(Object.keys(weightsByWeek(plans))).toEqual(['1']);
  });

  it('timed exercises target the top of the time range and ignore weight progression', () => {
    const plans = run(exercise({ metric: 'time', repRange: '30s-45s', startWeight: undefined }), [], []);
    expect(plans.every((p) => p.goalTime === 45 && p.goalWeight === undefined)).toBe(true);
  });

  it('is idempotent', () => {
    const ex = exercise();
    const plans = run(ex, [], []);
    const r = generatePlans({ exercise: ex, programWeeks: 4, plans, logs: [], frozenWeeks: new Set(), currentWeek: 1 });
    expect(r).toEqual({ create: [], update: [], remove: [] });
  });
});

describe('set types in double progression (worked examples, 8–12, +5, from 100)', () => {
  const ex100 = (over: Partial<Exercise> = {}) => exercise({ startWeight: 100, ...over });
  const typed = (l: SetLog, type: SetLog['type']): SetLog => ({ ...l, type });
  const week1 = (plans: SetPlan[]) => plans.filter((p) => p.week === 1).sort((a, b) => a.setNumber - b.setNumber);

  it('1. a warm-up-tagged set 1 neither blocks the bump nor changes the plan', () => {
    const ex = ex100();
    let plans = run(ex, [], []);
    const [s1, s2, s3] = week1(plans);
    plans = run(ex, plans, [typed(log(s1!, 8, 60), 'warmup'), log(s2!, 12), log(s3!, 12)], [1]);
    expect(weightsByWeek(plans)[2]).toEqual([105, 105, 105]);
  });

  it('2. an AMRAP last set must reach the top of the range too', () => {
    const ex = ex100({ lastSet: 'amrap' });
    const plans = run(ex, [], []);
    const [s1, s2, s3] = week1(plans);
    expect(weightsByWeek(run(ex, plans, [log(s1!, 12), log(s2!, 12), typed(log(s3!, 15), 'amrap')], [1]))[2]).toEqual([105, 105, 105]);
    expect(weightsByWeek(run(ex, plans, [log(s1!, 12), log(s2!, 12), typed(log(s3!, 10), 'amrap')], [1]))[2]).toEqual([100, 100, 100]);
  });

  it('3. a planned drop set, logged or skipped, is ignored', () => {
    const ex = ex100({ lastSet: 'drop', defaultSets: 4 });
    const plans = run(ex, [], []);
    const [s1, s2, s3, s4] = week1(plans);
    const top = [log(s1!, 12), log(s2!, 12), log(s3!, 12)];
    expect(weightsByWeek(run(ex, plans, [...top, typed(log(s4!, 9, 80), 'drop')], [1]))[2]).toEqual([105, 105, 105, 105]);
    expect(weightsByWeek(run(ex, plans, [...top, log(s4!, 0, undefined, false)], [1]))[2]).toEqual([105, 105, 105, 105]);
    // A planned drop set that was skipped isn't waived when it wasn't planned as one.
    expect(weightsByWeek(run(ex100({ defaultSets: 4 }), plans, [...top, log(s4!, 0, undefined, false)], [1]))[2]).toEqual([100, 100, 100, 100]);
  });

  it('4. a drop set added after the last set is ignored, and later weeks keep their sets', () => {
    let ex = ex100();
    let plans = run(ex, [], []);
    ex = { ...ex, weekSetCounts: { 1: 4 } };
    plans = run(ex, plans, [], [1], 4, 1);
    const [s1, s2, s3, s4] = week1(plans);
    plans = run(ex, plans, [log(s1!, 12), log(s2!, 12), log(s3!, 12), typed(log(s4!, 10, 80), 'drop')], [1]);
    expect(weightsByWeek(plans)[2]).toEqual([105, 105, 105]);
  });

  it('5. both AMRAP sets count once a set is added after a logged AMRAP set', () => {
    let ex = ex100({ lastSet: 'amrap' });
    let plans = run(ex, [], []);
    ex = { ...ex, weekSetCounts: { 1: 4 } };
    plans = run(ex, plans, [], [1], 4, 1);
    const [s1, s2, s3, s4] = week1(plans);
    expect(weightsByWeek(run(ex, plans, [log(s1!, 12), log(s2!, 12), typed(log(s3!, 13), 'amrap'), typed(log(s4!, 9), 'amrap')], [1]))[2]).toEqual([100, 100, 100]);
  });

  it('gives no bump when every set is a warm-up or drop', () => {
    const ex = ex100({ defaultSets: 2 });
    const plans = run(ex, [], []);
    const [s1, s2] = week1(plans);
    expect(weightsByWeek(run(ex, plans, [typed(log(s1!, 12), 'warmup'), typed(log(s2!, 12), 'drop')], [1]))[2]).toEqual([100, 100]);
  });
});

describe('how a set shows', () => {
  const goal = { weight: 100, reps: 12 };
  const set = (reps: number, type?: SetLog['type'], done = true) => ({ done, actualWeight: 80, actualReps: reps, type });

  it('is open, skipped, hit or missed', () => {
    expect(setStatus('weight_reps', goal, undefined)).toBe('open');
    expect(setStatus('weight_reps', goal, set(0, undefined, false))).toBe('skip');
    expect(setStatus('weight_reps', goal, { ...set(12), actualWeight: 100 })).toBe('hit');
    expect(setStatus('weight_reps', goal, set(12))).toBe('miss');
    expect(setStatus('weight_reps', goal, set(12, 'failure'))).toBe('miss');
  });

  it('is neither hit nor missed for a warm-up or drop set', () => {
    expect(setStatus('weight_reps', goal, set(12, 'drop'))).toBe('logged');
    expect(setStatus('weight_reps', goal, set(5, 'warmup'))).toBe('logged');
  });
});

describe('hitGoal', () => {
  const plan = materialize([{ week: 1, setNumber: 1, goalWeight: 65, goalReps: 12 }])[0]!;
  it('green when weight and reps meet the goal', () => {
    expect(hitGoal('weight_reps', effectiveGoal(plan), log(plan, 12))).toBe(true);
    expect(hitGoal('weight_reps', effectiveGoal(plan), log(plan, 11))).toBe(false);
    expect(hitGoal('weight_reps', effectiveGoal(plan), log(plan, 12, 60))).toBe(false);
    expect(hitGoal('weight_reps', effectiveGoal(plan), log(plan, 12, 65, false))).toBe(false);
  });
  it('says whether a set beat, met or missed the goal', () => {
    const g = effectiveGoal(plan);
    expect(goalResult('weight_reps', g, log(plan, 12))).toBe('at');
    expect(goalResult('weight_reps', g, log(plan, 13))).toBe('above');
    expect(goalResult('weight_reps', g, log(plan, 12, 70))).toBe('above');
    expect(goalResult('weight_reps', g, log(plan, 11, 70))).toBe('below');
    expect(goalResult('weight_reps', g, log(plan, 12, 65, false))).toBe('skipped');
  });
});

describe('the set form', () => {
  const EMOM = single({ kind: 'emom', every: 60, rounds: 10 });
  const AMRAP = single({ kind: 'amrap', time: 600 });
  const TABATA = single({ kind: 'tabata', work: 20, rest: 10, rounds: 8 });
  const TIMED: IntervalTimer = { blocks: [{ kind: 'work', time: 30 }, { kind: 'work', time: 30 }], repeat: 1, restBetween: 0 };
  const interval = (timer: IntervalTimer) => exercise({ metric: 'interval', timer });
  const plan = (goal: { goalWeight?: number; goalReps?: number; goalTime?: number }, override?: SetPlan['override']): SetPlan => ({ id: 's', programId: 'p', exerciseId: 'ex', week: 1, setNumber: 1, createdAt: T, updatedAt: T, ...goal, override });

  describe('starts at the goal', () => {
    it('weight and reps', () => {
      expect(goalValues(exercise(), plan({ goalWeight: 100, goalReps: 8 }), 95)).toEqual({ weight: 100, reps: 8, time: 0, rounds: 0 });
    });

    it("a drop set's weight at 80% of the set before, with its own goal reps", () => {
      expect(goalValues(exercise(), plan({ goalWeight: 185, goalReps: 10 }), 95, { type: 'drop', previous: 185 })).toEqual({ weight: 145, reps: 10, time: 0, rounds: 0 });
      expect(goalValues(exercise(), plan({ goalWeight: 185, goalReps: 10 }), 95, { type: 'amrap', previous: 185 })).toEqual({ weight: 185, reps: 10, time: 0, rounds: 0 });
      expect(goalValues(exercise(), plan({ goalWeight: 185, goalReps: 10 }), 95, { type: 'drop' })).toEqual({ weight: 185, reps: 10, time: 0, rounds: 0 });
    });

    it('weight and reps, a goal set by hand first', () => {
      expect(goalValues(exercise(), plan({ goalWeight: 100, goalReps: 8 }, { weight: 110, propagate: false }), 95)).toEqual({ weight: 110, reps: 8, time: 0, rounds: 0 });
    });

    it('the last weight lifted, when the goal has no weight', () => {
      expect(goalValues(exercise(), plan({ goalReps: 8 }), 95)).toEqual({ weight: 95, reps: 8, time: 0, rounds: 0 });
      expect(goalValues(exercise(), plan({ goalReps: 8 }), undefined)).toEqual({ weight: 0, reps: 8, time: 0, rounds: 0 });
    });

    it('reps only', () => {
      expect(goalValues(exercise({ metric: 'reps_only' }), plan({ goalReps: 15 }), undefined)).toEqual({ weight: 0, reps: 15, time: 0, rounds: 0 });
    });

    it('time', () => {
      expect(goalValues(exercise({ metric: 'time' }), plan({ goalTime: 45 }), undefined)).toEqual({ weight: 0, reps: 0, time: 45, rounds: 0 });
    });

    it('an EMOM as every round done in the full time', () => {
      expect(goalValues(interval(EMOM), plan({}), undefined)).toEqual({ weight: 0, reps: 0, time: 600, rounds: 10 });
    });

    it('an AMRAP, a tabata or a timed run as the full time and no rounds yet', () => {
      expect(goalValues(interval(AMRAP), plan({}), undefined)).toEqual({ weight: 0, reps: 0, time: 600, rounds: 0 });
      expect(goalValues(interval(TABATA), plan({}), undefined)).toEqual({ weight: 0, reps: 0, time: 230, rounds: 0 });
      expect(goalValues(interval(TIMED), plan({}), undefined)).toEqual({ weight: 0, reps: 0, time: 60, rounds: 0 });
    });
  });

  describe('matches its goal', () => {
    const goal = { weight: 100, reps: 8, time: 45, rounds: 0 };

    it('weight and reps: both', () => {
      expect(matchesGoal('weight_reps', goal, goal)).toBe(true);
      expect(matchesGoal('weight_reps', { ...goal, weight: 105 }, goal)).toBe(false);
      expect(matchesGoal('weight_reps', { ...goal, reps: 7 }, goal)).toBe(false);
      expect(matchesGoal('weight_reps', { ...goal, time: 0 }, goal)).toBe(true);
    });

    it('reps only: the reps', () => {
      expect(matchesGoal('reps_only', { ...goal, weight: 0 }, goal)).toBe(true);
      expect(matchesGoal('reps_only', { ...goal, reps: 9 }, goal)).toBe(false);
    });

    it('time: the time', () => {
      expect(matchesGoal('time', { ...goal, reps: 0 }, goal)).toBe(true);
      expect(matchesGoal('time', { ...goal, time: 30 }, goal)).toBe(false);
    });

    it('an interval set: always', () => {
      expect(matchesGoal('interval', { weight: 1, reps: 2, time: 3, rounds: 4 }, goal)).toBe(true);
    });
  });

  describe('is logged as', () => {
    const v = { weight: 100, reps: 8, time: 45, rounds: 6 };

    it('weight and reps', () => expect(actualsFor(exercise(), v)).toEqual({ weight: 100, reps: 8 }));
    it('reps only', () => expect(actualsFor(exercise({ metric: 'reps_only' }), v)).toEqual({ reps: 8 }));
    it('time', () => expect(actualsFor(exercise({ metric: 'time' }), v)).toEqual({ time: 45 }));
    it('an AMRAP: rounds and extra reps', () => expect(actualsFor(interval(AMRAP), v)).toEqual({ rounds: 6, reps: 8 }));
    it('an EMOM: rounds done', () => expect(actualsFor(interval(EMOM), v)).toEqual({ rounds: 6 }));
    it('a tabata: reps in the lowest round', () => expect(actualsFor(interval(TABATA), v)).toEqual({ reps: 8 }));
    it('a timed run, or an interval set with no timer: the time', () => {
      expect(actualsFor(interval(TIMED), v)).toEqual({ time: 45 });
      expect(actualsFor(exercise({ metric: 'interval' }), v)).toEqual({ time: 45 });
    });
  });
});
