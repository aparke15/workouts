import { SIDE, perSideOf } from '../domain/perSide';
import type { Exercise, GoalValues, Progression, SetType } from '../domain/types';
import { formatSeconds } from '../domain/repRange';
import { describeTimer, emomRounds, resultKind } from '../domain/intervals';

import { fmtNum } from '../domain/numbers';

export { fmtNum };

/**
 * A goal or a logged set, with "/ side" on whatever is per side: "25 lb / side × 10 / side".
 * `amrap`: the reps are a floor, "185 lb × 8+".
 */
export function fmtGoal(ex: Pick<Exercise, 'name' | 'metric' | 'progression' | 'timer' | 'perSide'>, g: GoalValues, amrap = false): string {
  const side = perSideOf(ex);
  const w = side.weight ? SIDE : '';
  const a = side.amount ? SIDE : '';
  const plus = amrap ? '+' : '';
  switch (ex.metric) {
    case 'weight_reps':
      return g.weight === undefined ? `${g.reps ?? '?'} reps${plus}${a}` : `${fmtNum(g.weight)} ${ex.progression.unit}${w} × ${g.reps ?? '?'}${plus}${a}`;
    case 'reps_only':
      return `${g.reps ?? '?'} reps${plus}${a}`;
    case 'time':
      return g.time === undefined ? '—' : `${formatSeconds(g.time)}${a}`;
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

/** A set type in words, as the type sheet and the set's label say it. */
export const SET_TYPE_NAMES: Record<SetType, string> = { warmup: 'warm-up', drop: 'drop', failure: 'to failure', amrap: 'AMRAP' };

/** Why the server refused a record, from the reasons push_records gives (supabase/schema.sql). */
export function refusedReason(reason: string): string {
  switch (reason) {
    case 'too large':
      return 'too large to save to the server';
    case 'only the trainer can change programs':
      return 'only your trainer can change programs';
    case 'only your client writes their workout notes':
      return 'only your client can write their workout notes';
    default:
      return "the server can't read it";
  }
}

/** Names a record for the person: "the weigh-in on 2026-12-03", "the program “block 1”". */
export function describeRecord(kind: string, data?: object): string {
  const d = (data ?? {}) as { name?: unknown; date?: unknown };
  const name = typeof d.name === 'string' && d.name.trim() ? ` “${d.name.trim()}”` : '';
  const date = typeof d.date === 'string' ? ` on ${d.date}` : '';
  switch (kind) {
    case 'programs':
      return `the program${name}`;
    case 'days':
      return `the day${name}`;
    case 'exercises':
      return `the exercise${name}`;
    case 'setPlans':
      return 'a planned set';
    case 'setLogs':
      return 'a logged set';
    case 'exerciseNotes':
      return 'a workout note';
    case 'noteReplies':
      return 'a reply to a workout note';
    case 'workouts':
      return 'a workout';
    case 'programStates':
      return "a program's status";
    case 'bodyEntries':
      return `the weigh-in${date}`;
    case 'accountSettings':
      return 'your settings';
    case 'timers':
      return `the timer${name}`;
    default:
      return 'a record';
  }
}

export const cx = (...c: (string | false | undefined | null)[]): string => c.filter(Boolean).join(' ');
