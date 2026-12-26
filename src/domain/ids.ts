import type { ID } from './types';

/**
 * Planned sets get an id derived from their slot, so two devices that generate the same
 * set (exercise, week, set number) create the same record instead of a duplicate.
 */
export const planIdFor = (exerciseId: ID, week: number, setNumber: number): ID => `${exerciseId}:w${week}:s${setNumber}`;

/** One check-in per week, the same id on every device (see CheckIn). */
export const checkInIdFor = (weekStart: string): ID => `checkin-${weekStart}`;

/** One workout note per exercise and week, the same id on every device (see ExerciseNote). */
export const exerciseNoteIdFor = (exerciseId: ID, week: number): ID => `${exerciseId}:w${week}:note`;
/** The trainer's reply to that note: one per exercise and week. */
export const noteReplyIdFor = (exerciseId: ID, week: number): ID => `${exerciseId}:w${week}:reply`;

/*
 * A device copy (domain/deviceCopy.ts) holds the same training as the program it was made from.
 * Each of its records says which one it's a copy of in its id, `devcopy-<token>-<original id>`,
 * so training kept in both is counted once (domain/training.ts) with nothing new stored.
 */
const COPIED = /^devcopy-[^-]+-/;
/** Longest copied id: an exercise's, with the longest slot (`:w104:reply`) after it, fits in LIMITS.id. */
const COPIED_MAX = 89;

export const isCopiedId = (id: ID): boolean => COPIED.test(id);

/** How many copies away from the original an id is (0: not a copied record). */
export function copyDepth(id: ID): number {
  let n = 0;
  for (; COPIED.test(id); n++) id = id.replace(COPIED, '');
  return n;
}

/** The id of the record this one was first copied from, or its own. */
export function originOf(id: ID): ID {
  while (COPIED.test(id)) id = id.replace(COPIED, '');
  return id;
}

/** A new id for a copy of `old`. `fresh`: a random id, used as it is when `old` is too long to name. */
export function copiedIdFor(old: ID, fresh: ID): ID {
  const token = fresh.replaceAll('-', '').slice(0, 10);
  return [`devcopy-${token}-${old}`, `devcopy-${token}-${originOf(old)}`].find((id) => id.length <= COPIED_MAX) ?? fresh;
}
