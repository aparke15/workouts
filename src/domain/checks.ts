import { MARK_COLORS } from './types';

/*
 * The small checks record validators are built from (see kinds.ts), and the limits they enforce.
 * Beyond the right shape, numbers must be in sane ranges: a program of a billion weeks or an
 * exercise with a billion sets would hang the app that tries to plan it.
 */

export const LIMITS = {
  weeks: 104,
  sets: 50,
  name: 200,
  notes: 100_000,
  /** An exercise's notes, the trainer's or a workout's. */
  exerciseNote: 2000,
  id: 100,
  value: 100_000,
  /** One library tag on a program, and how many a program can have. */
  tag: 30,
  tags: 10,
  /** A weekly check-in's free text. */
  checkIn: 1000,
} as const;

export type Obj = Record<string, unknown>;

export const isObj = (v: unknown): v is Obj => typeof v === 'object' && v !== null && !Array.isArray(v);
export const num = (v: unknown, min = -Infinity, max = Infinity): boolean => typeof v === 'number' && Number.isFinite(v) && v >= min && v <= max;
export const int = (v: unknown, min: number, max: number): boolean => num(v, min, max) && Number.isInteger(v);
export const opt = (v: unknown, check: (v: unknown) => boolean): boolean => v === undefined || v === null || check(v);
export const str = (v: unknown, max: number): boolean => typeof v === 'string' && v.length <= max;
export const id = (v: unknown): boolean => typeof v === 'string' && v.length > 0 && v.length <= LIMITS.id;
export const oneOf = (v: unknown, options: readonly string[]): boolean => typeof v === 'string' && options.includes(v);
export const week = (v: unknown) => int(v, 1, LIMITS.weeks);
export const value = (v: unknown) => num(v, 0, LIMITS.value);
export const tags = (v: unknown) => Array.isArray(v) && v.length <= LIMITS.tags && v.every((t) => typeof t === 'string' && t.length > 0 && t.length <= LIMITS.tag);

export function weekSetCounts(v: unknown): boolean {
  if (!isObj(v)) return false;
  const entries = Object.entries(v);
  return entries.length <= LIMITS.weeks && entries.every(([w, n]) => week(Number(w)) && int(n, 0, LIMITS.sets));
}

export const DATE = /^\d{4}-\d{2}-\d{2}$/;
// One emoji (with skin tones, variation selectors or joined parts), nothing else.
const EMOJI = /^\p{Extended_Pictographic}(?:\p{Emoji_Modifier}|️|‍\p{Extended_Pictographic})*$/u;

export const isMarkEmoji = (v: unknown): boolean => typeof v === 'string' && v.length <= 16 && EMOJI.test(v);

export function calendarMark(v: unknown): boolean {
  if (!isObj(v)) return false;
  if (v['kind'] === 'color') return oneOf(v['color'], MARK_COLORS);
  return v['kind'] === 'emoji' && isMarkEmoji(v['emoji']);
}

/** Account plate settings: per unit (lb, kg), a bar weight and 1–12 different plate sizes. */
export function platesCheck(v: unknown): boolean {
  if (!isObj(v)) return false;
  return Object.entries(v).every(([unit, set]) => {
    if (unit !== 'lb' && unit !== 'kg') return false;
    if (set === undefined) return true;
    if (!isObj(set) || !num(set['bar'], 0, 1000)) return false;
    const plates = set['plates'];
    return Array.isArray(plates) && plates.length >= 1 && plates.length <= 12 && plates.every((p) => num(p, 0.01, 200)) && new Set(plates).size === plates.length;
  });
}
