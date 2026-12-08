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
