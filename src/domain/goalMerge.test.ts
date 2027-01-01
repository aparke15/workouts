import { describe, expect, it } from 'vitest';
import goalMerge from '../../fixtures/replication/goal-merge.json' with { type: 'json' };
import copiedGoals from '../../fixtures/replication/copied-goals.json' with { type: 'json' };
import { chosenAt, choicePerSet, goalTime, mergeAnswer, mergePlans, pickPlan, sameGoal } from './goalMerge';
import type { SetPlan } from './types';

/** The two versions of a case, the one that wins as a whole row first. The database runs the same cases (schema.test.ts). */
const cases = goalMerge.cases.map(({ name, versions, merged }) => {
  const [a, b] = versions.map((v) => ({ ...goalMerge.plan, ...v }) as SetPlan) as [SetPlan, SetPlan];
  return { name, newer: a.updatedAt > b.updatedAt ? a : b, older: a.updatedAt > b.updatedAt ? b : a, merged: { ...goalMerge.plan, ...merged } as SetPlan };
});

const plan = (fields: Partial<SetPlan>): SetPlan => ({ ...goalMerge.plan, updatedAt: 1000, ...fields });
const goal = (weight: number) => ({ override: { weight, reps: 5, propagate: false } });

describe('two versions of a set plan', () => {
  it.each(cases.map((c) => [c.name, c] as const))('%s', (_name, { newer, older, merged }) => {
    expect(mergePlans(newer, older)).toEqual(merged);
    // Merging what came out with either again changes nothing.
    expect(mergePlans(merged, newer)).toBe(merged);
    expect(mergePlans(merged, older)).toBe(merged);
  });

  it('takes the goal chosen last, whichever version is picked to win', () => {
    const chosen = plan({ ...goal(80), overrideAt: 900, updatedAt: 900 });
    const other = plan({ goalWeight: 50, updatedAt: 5000 });
    expect(mergePlans(chosen, other)).toBe(chosen);
    expect(mergePlans(other, chosen)).toMatchObject({ goalWeight: 50, ...goal(80), overrideAt: 900, updatedAt: 5001 });
  });

  it("reads a time that isn't a number as none", () => {
    expect(goalTime(plan({ overrideAt: 'soon' as unknown as number }))).toBe(0);
    expect(goalTime(plan({}))).toBe(0);
    expect(goalTime(undefined)).toBe(0);
  });
});

describe('the time of a choice', () => {
  it('is now, or just after the choice it replaces when this clock is behind', () => {
    expect(chosenAt(5000, plan({}))).toBe(5000);
    expect(chosenAt(5000, plan({ overrideAt: 4000 }))).toBe(5000);
    expect(chosenAt(5000, plan({ overrideAt: 9000 }))).toBe(9001);
    expect(chosenAt(5000, plan({ overrideAt: 9000 }), plan({ overrideAt: 9500 }), undefined)).toBe(9501);
  });

  it('goes on a version picked in a review only if the goals differ', () => {
    const here = plan({ ...goal(60), overrideAt: 700, updatedAt: 6000 });
    const there = plan({ ...goal(80), overrideAt: 900, updatedAt: 9000 });
    expect(pickPlan(here, there, 5000)).toEqual({ ...here, overrideAt: 5000, updatedAt: 9001 });
    expect(pickPlan(there, here, 12_000)).toEqual({ ...there, overrideAt: 12_000, updatedAt: 12_000 });
    // Only the goals the app worked out differ: nobody chose a goal.
    const [worked, other] = [plan({ goalWeight: 50, updatedAt: 6000 }), plan({ goalWeight: 45, updatedAt: 9000 })];
    expect(pickPlan(worked, other, 12_000)).toEqual({ ...worked, updatedAt: 12_000 });
    expect(pickPlan({ ...worked, ...goal(80) }, { ...other, ...goal(80), overrideAt: 900 }, 12_000)).toEqual({ ...worked, ...goal(80), overrideAt: 900, updatedAt: 12_000 });
  });
});

describe("the server's answer to a set plan it didn't take as sent", () => {
  const sent = plan({ ...goal(80), overrideAt: 4000, updatedAt: 4000 });

  it("puts back a goal that a database from before goal times dropped", () => {
    const answer = plan({ goalWeight: 50, updatedAt: 5000 });
    expect(mergeAnswer('setPlans', answer, sent)).toEqual({ ...answer, ...goal(80), overrideAt: 4000, updatedAt: 5001 });
    // So does clearing one: without its time, an earlier goal from another phone would come back.
    const cleared = plan({ overrideAt: 4000, updatedAt: 4000 });
    expect(mergeAnswer('setPlans', answer, cleared)).toEqual({ ...answer, overrideAt: 4000, updatedAt: 5001 });
  });

  it('is final when it has the goal with an earlier time because our clock is far ahead', () => {
    const ahead = { ...sent, overrideAt: 9_000_000, updatedAt: 9_000_000 };
    const answer = plan({ ...goal(80), overrideAt: 5000, updatedAt: 5000 });
    expect(mergeAnswer('setPlans', answer, ahead)).toBe(answer);
    // Without that, an earlier time is one the database never compared.
    expect(mergeAnswer('setPlans', plan({ ...goal(80), overrideAt: 3000, updatedAt: 5000 }), sent)).toMatchObject({ ...goal(80), overrideAt: 4000 });
  });

  it('is final when it has a later goal, and for every other kind', () => {
    const answer = plan({ ...goal(90), overrideAt: 4500, updatedAt: 5000 });
    expect(mergeAnswer('setPlans', answer, sent)).toBe(answer);
    const log = plan({ goalWeight: 50, updatedAt: 5000 });
    expect(mergeAnswer('setLogs', log, sent)).toBe(log);
  });
});

it('compares goals by what they ask for', () => {
  expect(sameGoal(plan({}), plan({ override: undefined }))).toBe(true);
  expect(sameGoal(undefined, plan({ override: null as unknown as undefined }))).toBe(true);
  expect(sameGoal(plan(goal(80)), plan({ override: { propagate: false, reps: 5, weight: 80, time: undefined } }))).toBe(true);
  expect(sameGoal(plan(goal(80)), plan({ override: { weight: 80, reps: 5, propagate: true } }))).toBe(false);
  expect(sameGoal(plan(goal(80)), plan({}))).toBe(false);
});

describe('several live plans for one set', () => {
  it.each(copiedGoals.cases.map((c) => [c.name, c] as const))('keeps %s', (_name, { versions, kept }) => {
    const plans = versions.map((v) => ({ ...copiedGoals.plan, ...v }) as SetPlan);
    for (const order of [plans, [...plans].reverse()]) expect(choicePerSet(order).map((p) => p.id)).toEqual(kept === null ? [] : [kept]);
  });

  it('chooses per exercise, week and set', () => {
    const at = (id: string, fields: Partial<SetPlan>) => plan({ id, ...goal(80), ...fields });
    const all = [at('a', { week: 1, setNumber: 1 }), at('b', { week: 1, setNumber: 2 }), at('c', { week: 2, setNumber: 1 }), at('d', { exerciseId: 'press', week: 1, setNumber: 1 })];
    expect(choicePerSet(all)).toEqual(all);
  });
});
