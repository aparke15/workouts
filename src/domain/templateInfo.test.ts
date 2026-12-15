import { describe, expect, it } from 'vitest';
import { estimateMinutes, groupMoves, liftsOf, matches, matchesWorkout, minutesText, type TemplateMove } from './templateInfo';
import type { Equipment } from './library';

const move = (name: string, metric: TemplateMove['metric'], repRange: string, defaultSets: number, restSeconds: number, extra: Partial<TemplateMove> = {}): TemplateMove => ({
  name,
  metric,
  repRange,
  defaultSets,
  restSeconds,
  progression: { type: 'none', increment: 0, unit: 'lb' },
  ...extra,
});
const squat = move('back squat', 'weight_reps', '6-10', 3, 120);
const tabata = move('tabata', 'interval', '1', 1, 0, { timer: { blocks: [{ kind: 'tabata', work: 20, rest: 10, rounds: 8 }], repeat: 1, restBetween: 0 } });

describe('how long a workout takes', () => {
  it('adds up work, rests and setting up, without the last rest', () => {
    // 3 × (40 + 120) + 60 to set up = 540; 3 × (60 + 60) = 360; less the last minute's rest: 14 minutes.
    expect(estimateMinutes([squat, move('plank', 'time', '30s-60s', 3, 60)])).toBe(15);
    expect(estimateMinutes([tabata])).toBe(5);
    expect(estimateMinutes([])).toBe(5);
  });

  it('counts both sides, and rests a superset once a round', () => {
    const hold = move('pigeon stretch', 'time', '60s', 5, 0);
    expect(estimateMinutes([hold])).toBe(5);
    expect(estimateMinutes([{ ...hold, perSide: { amount: true } }])).toBe(10);
    const row = move('seated cable row', 'weight_reps', '8-12', 3, 120);
    expect(estimateMinutes([squat, row])).toBe(15);
    expect(estimateMinutes([{ ...squat, supersetWithNext: true }, row])).toBe(10);
    expect(groupMoves([{ ...squat, supersetWithNext: true }, row, tabata]).map((g) => g.length)).toEqual([2, 1]);
  });

  it('says a range when the days differ a lot', () => {
    const long = [squat, squat, squat, squat];
    expect(minutesText([[squat], [squat]])).toBe('~5 min');
    expect(minutesText([[tabata], long])).toBe('~5-35 min');
  });
});

describe('filters', () => {
  const tpl = (days: number, level: 'beginner' | 'advanced', equipment: Equipment[]) => ({ days: Array.from({ length: days }, (_, i) => ({ name: `${i}` })), level, equipment });

  it('match on all that are picked', () => {
    const home = tpl(3, 'beginner', ['dumbbell', 'bodyweight']);
    expect(matches(home, {})).toBe(true);
    expect(matches(home, { days: 3, level: 'beginner', equipment: 'dumbbells' })).toBe(true);
    expect(matches(home, { days: 4, level: 'beginner' })).toBe(false);
    expect(matches(home, { days: 3, level: 'advanced' })).toBe(false);
    expect(matches(home, { equipment: 'no equipment' })).toBe(false);
    expect(matches(tpl(3, 'beginner', ['barbell', 'dumbbell']), { equipment: 'dumbbells' })).toBe(false);
    // What needs nothing can be done with dumbbells around too.
    expect(matches(tpl(3, 'beginner', ['bodyweight']), { equipment: 'dumbbells' })).toBe(true);
  });

  it('keep short workouts', () => {
    const long = { equipment: ['barbell' as const], exercises: [squat, squat, squat, squat] };
    expect(matchesWorkout(long, {})).toBe(true);
    expect(matchesWorkout(long, { short: true })).toBe(false);
    expect(matchesWorkout({ equipment: [], exercises: [squat] }, { short: true, equipment: 'no equipment' })).toBe(true);
  });
});

describe('the lifts to set start weights for', () => {
  it('are one per history, in the order they come up, with their days', () => {
    const lifts = liftsOf({
      days: [
        { name: 'a', exercises: [squat, move('plank', 'time', '30s', 1, 0)] },
        { name: 'b', exercises: [move('lateral raise', 'weight_reps', '12-20', 2, 60), { ...squat, name: 'squat', repRange: '3-5' }] },
      ],
    });
    expect(lifts.map((l) => [l.key, l.name, l.days, l.repRange])).toEqual([
      ['back squat', 'back squat', ['a', 'b'], '6-10'],
      ['lateral raise', 'lateral raise', ['b'], '12-20'],
    ]);
    expect(lifts[1]!.perSide).toEqual({ weight: true });
  });
});
