import type { Exercise, GoalValues, Progression } from '../domain/types';
import { formatSeconds } from '../domain/repRange';
import { describeTimer, emomRounds, resultKind } from '../domain/intervals';

import { fmtNum } from '../domain/numbers';

export { fmtNum };

export function fmtGoal(ex: Pick<Exercise, 'metric' | 'progression' | 'timer'>, g: GoalValues): string {
  switch (ex.metric) {
    case 'weight_reps':
      return g.weight === undefined ? `${g.reps ?? '?'} reps` : `${fmtNum(g.weight)} ${ex.progression.unit} × ${g.reps ?? '?'}`;
    case 'reps_only':
      return `${g.reps ?? '?'} reps`;
    case 'time':
      return g.time === undefined ? '—' : formatSeconds(g.time);
    case 'interval':
      return ex.timer ? describeTimer(ex.timer) : 'timer';
  }
}

/** How an interval set went: AMRAP rounds and extra reps, EMOM rounds of all, tabata's lowest round, or time. */
export function fmtResult(ex: Pick<Exercise, 'timer'>, r: { reps?: number; time?: number; rounds?: number }): string {
  const kind = ex.timer ? resultKind(ex.timer) : 'time';
  switch (kind) {
    case 'amrap':
      return `${r.rounds ?? 0} rounds${r.reps ? ` + ${r.reps}` : ''}`;
    case 'emom':
      return `${r.rounds ?? 0}/${ex.timer ? emomRounds(ex.timer) : '?'} rounds`;
    case 'tabata':
      return `${r.reps ?? 0} reps, lowest round`;
    case 'time':
      return r.time === undefined ? 'done' : `done · ${formatSeconds(r.time)}`;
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
