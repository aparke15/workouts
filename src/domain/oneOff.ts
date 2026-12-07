/*
 * One-off workouts: training the person chose that day, not part of any program. Each space
 * keeps them in one hidden program (`ONE_OFFS_ID`): every one-off is a day of it, in its only
 * week, with the exercises picked for it. So logging, the calendar, history and records treat
 * them like any workout. The program never shows in program lists. Its id is fixed, so every
 * phone in a space (trainer's and client's) adds to the same one; a client may create it and
 * its days, and nothing else of the kind (supabase/schema.sql).
 */

export const ONE_OFFS_ID = 'one-offs';

export const isOneOffs = (programId: string): boolean => programId === ONE_OFFS_ID;

/** The one week every one-off is in. */
export const ONE_OFF_WEEK = 1;
