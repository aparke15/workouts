import type { Exercise, GoalValues, Progression } from '../domain/types';
import { formatSeconds } from '../domain/repRange';

import { fmtNum } from '../domain/numbers';

export { fmtNum };

export function fmtGoal(ex: Pick<Exercise, 'metric' | 'progression'>, g: GoalValues): string {
  switch (ex.metric) {
    case 'weight_reps':
      return g.weight === undefined ? `${g.reps ?? '?'} reps` : `${fmtNum(g.weight)} ${ex.progression.unit} × ${g.reps ?? '?'}`;
    case 'reps_only':
      return `${g.reps ?? '?'} reps`;
    case 'time':
      return g.time === undefined ? '—' : formatSeconds(g.time);
  }
}

export function fmtProgression(p: Progression): string {
  switch (p.type) {
    case 'none':
      return 'no progression';
    case 'fixed_increment':
      return `+${fmtNum(p.increment)} ${p.unit} / week`;
    case 'double_progression':
      return `double progression, +${fmtNum(p.increment)} ${p.unit}`;
  }
}

export const cx = (...c: (string | false | undefined | null)[]): string => c.filter(Boolean).join(' ');
