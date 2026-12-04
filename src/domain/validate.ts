import type { AccountKind, RecordKind } from '../db/db';
import { THEME_NAMES, isHex } from './theme';
import { isValidTimer } from './intervals';
import { MARK_COLORS } from './types';

/*
 * Checks a record that came from somewhere else (another device in the space, or an imported
 * file) before it's stored. Beyond the right shape, numbers must be in sane ranges: a program
 * of a billion weeks or an exercise with a billion sets would hang the app that tries to plan
 * it. Anything outside these limits is dropped.
 */

export const LIMITS = {
  weeks: 104,
  sets: 50,
  name: 200,
  notes: 100_000,
  id: 100,
  value: 100_000,
} as const;

type Obj = Record<string, unknown>;

const isObj = (v: unknown): v is Obj => typeof v === 'object' && v !== null && !Array.isArray(v);
const num = (v: unknown, min = -Infinity, max = Infinity): boolean => typeof v === 'number' && Number.isFinite(v) && v >= min && v <= max;
const int = (v: unknown, min: number, max: number): boolean => num(v, min, max) && Number.isInteger(v);
const opt = (v: unknown, check: (v: unknown) => boolean): boolean => v === undefined || v === null || check(v);
const str = (v: unknown, max: number): boolean => typeof v === 'string' && v.length <= max;
const id = (v: unknown): boolean => typeof v === 'string' && v.length > 0 && v.length <= LIMITS.id;
const oneOf = (v: unknown, options: readonly string[]): boolean => typeof v === 'string' && options.includes(v);
const week = (v: unknown) => int(v, 1, LIMITS.weeks);
const value = (v: unknown) => num(v, 0, LIMITS.value);

function weekSetCounts(v: unknown): boolean {
  if (!isObj(v)) return false;
  const entries = Object.entries(v);
  return entries.length <= LIMITS.weeks && entries.every(([w, n]) => week(Number(w)) && int(n, 0, LIMITS.sets));
}

const CHECKS: Record<RecordKind, (d: Obj) => boolean> = {
  programs: (d) =>
    str(d['name'], LIMITS.name) && week(d['weeks']) && opt(d['notes'], (v) => str(v, LIMITS.notes)) && typeof d['isTemplate'] === 'boolean' && opt(d['endedAt'], num) && opt(d['draft'], (v) => typeof v === 'boolean') && opt(d['cycleWeeks'], week) && opt(d['type'], (v) => oneOf(v, ['strength', 'cardio', 'mobility'])),
  programStates: (d) =>
    id(d['programId']) && oneOf(d['status'], ['active', 'next', 'inactive', 'ended']) && opt(d['after'], id) && opt(d['endedAt'], num),
  days: (d) => id(d['programId']) && str(d['name'], LIMITS.name) && num(d['order']) && oneOf(d['type'], ['strength', 'cardio']) && opt(d['notes'], (v) => str(v, LIMITS.notes)),
  exercises: (d) => {
    const p = d['progression'];
    return (
      id(d['programId']) &&
      id(d['dayId']) &&
      str(d['name'], LIMITS.name) &&
      num(d['order']) &&
      oneOf(d['metric'], ['weight_reps', 'time', 'reps_only', 'interval']) &&
      (d['metric'] === 'interval' ? isValidTimer(d['timer']) : d['timer'] === undefined || d['timer'] === null) &&
      str(d['repRange'], 40) &&
      int(d['defaultSets'], 0, LIMITS.sets) &&
      opt(d['startWeight'], value) &&
      isObj(p) &&
      oneOf(p['type'], ['none', 'fixed_increment', 'double_progression']) &&
      num(p['increment'], 0, 1000) &&
      oneOf(p['unit'], ['lb', 'kg']) &&
      int(d['restSeconds'], 0, 3600) &&
      weekSetCounts(d['weekSetCounts']) &&
      week(d['activeFromWeek']) &&
      opt(d['activeUntilWeek'], (v) => int(v, 0, LIMITS.weeks)) &&
      opt(d['replacedById'], id) &&
      opt(d['perSide'], (v) => isObj(v) && opt(v['weight'], (b) => typeof b === 'boolean') && opt(v['amount'], (b) => typeof b === 'boolean'))
    );
  },
  setPlans: (d) => {
    const o = d['override'];
    return (
      id(d['programId']) &&
      id(d['exerciseId']) &&
      week(d['week']) &&
      int(d['setNumber'], 1, LIMITS.sets) &&
      opt(d['goalWeight'], value) &&
      opt(d['goalReps'], value) &&
      opt(d['goalTime'], value) &&
      opt(o, (v) => isObj(v) && typeof v['propagate'] === 'boolean' && opt(v['weight'], value) && opt(v['reps'], value) && opt(v['time'], value))
    );
  },
  setLogs: (d) =>
    id(d['programId']) &&
    id(d['exerciseId']) &&
    id(d['setPlanId']) &&
    week(d['week']) &&
    num(d['date'], 0) &&
    typeof d['done'] === 'boolean' &&
    opt(d['actualWeight'], value) &&
    opt(d['actualReps'], value) &&
    opt(d['actualTime'], value) &&
    opt(d['actualRounds'], value) &&
    opt(d['note'], (v) => str(v, 1000)),
  workouts: (d) => id(d['programId']) && id(d['dayId']) && week(d['week']) && num(d['startedAt'], 0) && num(d['endedAt'], 0) && num(d['activeMs'], 0, 7 * 86400_000),
};

const DATE = /^\d{4}-\d{2}-\d{2}$/;
// One emoji (with skin tones, variation selectors or joined parts), nothing else.
const EMOJI = /^\p{Extended_Pictographic}(?:\p{Emoji_Modifier}|\uFE0F|\u200D\p{Extended_Pictographic})*$/u;

export const isMarkEmoji = (v: unknown): boolean => typeof v === 'string' && v.length <= 16 && EMOJI.test(v);

function calendarMark(v: unknown): boolean {
  if (!isObj(v)) return false;
  if (v['kind'] === 'color') return oneOf(v['color'], MARK_COLORS);
  return v['kind'] === 'emoji' && isMarkEmoji(v['emoji']);
}

const ACCOUNT_CHECKS: Record<AccountKind, (d: Obj) => boolean> = {
  bodyEntries: (d) =>
    typeof d['date'] === 'string' && DATE.test(d['date']) && oneOf(d['unit'], ['lb', 'kg']) && opt(d['weight'], (v) => num(v, 1, 1500)) && opt(d['bodyFat'], (v) => num(v, 1, 80)),
  accountSettings: (d) =>
    opt(d['unit'], (v) => oneOf(v, ['lb', 'kg'])) &&
    opt(d['mark'], calendarMark) &&
    opt(d['workoutView'], (v) => oneOf(v, ['programs', 'combined'])) &&
    opt(d['theme'], (v) => oneOf(v, THEME_NAMES)) &&
    opt(d['customTheme'], (v) => isObj(v) && isHex(v['base']) && isHex(v['ink']) && isHex(v['accent'])) &&
    opt(d['countdown'], (v) => typeof v === 'number' && [0, 3, 5, 10].includes(v)),
  timers: (d) => str(d['name'], LIMITS.name) && isValidTimer(d['timer']),
};

/** True if `data` is a sane personal record of `kind` (body weight entry, account settings). */
export function isValidAccountRecord(kind: AccountKind, data: unknown): boolean {
  if (!isObj(data) || !id(data['id']) || !num(data['updatedAt'], 0) || !opt(data['createdAt'], (v) => num(v, 0))) return false;
  if (data['deletedAt'] !== undefined && data['deletedAt'] !== null) return num(data['deletedAt'], 0);
  return ACCOUNT_CHECKS[kind](data);
}

/** True if `data` is a sane record of `kind`. Deletion markers only need their ids. */
export function isValidRecord(kind: RecordKind, data: unknown): boolean {
  if (!isObj(data) || !id(data['id']) || !num(data['updatedAt'], 0) || !opt(data['createdAt'], (v) => num(v, 0))) return false;
  if (data['deletedAt'] !== undefined && data['deletedAt'] !== null) return num(data['deletedAt'], 0);
  return CHECKS[kind](data);
}
