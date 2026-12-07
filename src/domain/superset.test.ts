import { describe, expect, it } from 'vitest';
import { afterSupersetSet, groupSupersets, isLinkedToNext, linkToNext, supersetLabels, supersetOf, supersetRest } from './superset';
import type { Exercise } from './types';

const ex = (id: string, supersetId?: string, restSeconds = 60): Exercise => ({
  id,
  supersetId,
  restSeconds,
  programId: 'p',
  dayId: 'd',
  name: id,
  order: 0,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 3,
  progression: { type: 'none', increment: 0, unit: 'lb' },
  weekSetCounts: {},
  activeFromWeek: 1,
  createdAt: 0,
  updatedAt: 0,
});
const ids = (groups: Exercise[][]) => groups.map((g) => g.map((e) => e.id));
let n = 0;
const newId = () => `s${++n}`;

describe('supersets', () => {
  it('group exercises next to each other with the same superset', () => {
    const day = [ex('a'), ex('b', 'x'), ex('c', 'x'), ex('d', 'x'), ex('e', 'y'), ex('f')];
    expect(ids(groupSupersets(day))).toEqual([['a'], ['b', 'c', 'd'], ['e'], ['f']]);
    expect(supersetOf(day, 'c')?.map((e) => e.id)).toEqual(['b', 'c', 'd']);
    expect(supersetOf(day, 'e')).toBeUndefined();
    expect(isLinkedToNext(day, 1)).toBe(true);
    expect(isLinkedToNext(day, 3)).toBe(false);
  });

  it("split where they aren't next to each other", () => {
    expect(ids(groupSupersets([ex('a', 'x'), ex('b', 'x'), ex('c'), ex('d', 'x'), ex('e', 'x')]))).toEqual([['a', 'b'], ['c'], ['d', 'e']]);
  });

  it('link an exercise with the next one, joining supersets', () => {
    expect(linkToNext([ex('a'), ex('b'), ex('c')], 0, true, () => 'new')).toEqual(
      new Map([
        ['a', 'new'],
        ['b', 'new'],
      ]),
    );
    // A third exercise joins the superset before it.
    expect(linkToNext([ex('a', 'x'), ex('b', 'x'), ex('c')], 1, true, newId)).toEqual(new Map([['c', 'x']]));
    // Two supersets become one.
    expect(linkToNext([ex('a', 'x'), ex('b', 'x'), ex('c', 'y'), ex('d', 'y')], 1, true, newId)).toEqual(
      new Map([
        ['c', 'x'],
        ['d', 'x'],
      ]),
    );
  });

  it('unlink, leaving an exercise on its own with no superset, or splitting one in two', () => {
    expect(linkToNext([ex('a', 'x'), ex('b', 'x')], 0, false, newId)).toEqual(
      new Map([
        ['a', undefined],
        ['b', undefined],
      ]),
    );
    expect(linkToNext([ex('a', 'x'), ex('b', 'x'), ex('c', 'x'), ex('d', 'x')], 1, false, () => 'new')).toEqual(
      new Map([
        ['c', 'new'],
        ['d', 'new'],
      ]),
    );
  });

  it('go through each exercise in a round, then rest and start the next round', () => {
    const ss = [ex('a'), ex('b'), ex('c')];
    const left = (...open: string[]) => (id: string) => open.includes(id);
    expect(afterSupersetSet(ss, 'a', left('a', 'b', 'c'))).toEqual({ next: ss[1], rest: false });
    expect(afterSupersetSet(ss, 'c', left('a', 'b', 'c'))).toEqual({ next: ss[0], rest: true });
    // b has run out of sets: rounds skip it.
    expect(afterSupersetSet(ss, 'a', left('a', 'c'))).toEqual({ next: ss[2], rest: false });
    expect(afterSupersetSet(ss, 'b', left('a'))).toEqual({ next: ss[0], rest: true });
    expect(afterSupersetSet(ss, 'c', left())).toEqual({ rest: false });
  });

  it('rest as long as the longest rest in the superset', () => {
    expect(supersetRest([ex('a', 'x', 0), ex('b', 'x', 90), ex('c', 'x', 60)])).toBe(90);
  });

  it('are labeled the way program sheets do: groups lettered, superset exercises numbered', () => {
    expect(supersetLabels([ex('a'), ex('b', 'x'), ex('c', 'x'), ex('d')])).toEqual(
      new Map([
        ['b', 'B1'],
        ['c', 'B2'],
      ]),
    );
  });
});
