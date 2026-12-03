import { trainingByDay, fromKey, type TrainingInput } from './calendar';
import { PROGRAM_TYPES, effectiveState, programType } from './programState';
import type { Program, ProgramState, ProgramType } from './types';

/*
 * A trainer's clients at a glance: for each client, when they last trained, how often over the
 * last few weeks, and what they're on. Worked out from records read from each client's space;
 * pure, so the same rules as the calendar apply (a workout, or sets logged without one).
 */

export const OVERVIEW_WEEKS = 4;

export interface ClientSummary {
  /** Start of the last day with training, local time. */
  lastTrained?: number;
  /** Days trained in each of the last OVERVIEW_WEEKS weeks (Sunday to Saturday), oldest first; the last is this week. */
  weeks: number[];
  /** Current programs, one per type, in the workout tab's order. */
  active: { name: string; type: ProgramType }[];
}

export interface ClientRecords extends TrainingInput {
  programs: Program[];
  states: ProgramState[];
}

const startOfWeek = (t: number): number => {
  const d = new Date(t);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() - d.getDay()).getTime();
};

export function summarizeClient(r: ClientRecords, now: number): ClientSummary {
  const live = <T extends { deletedAt?: number }>(xs: T[]) => xs.filter((x) => x.deletedAt === undefined);
  const programs = live(r.programs).filter((p) => !p.isTemplate && !p.draft);
  const byDay = trainingByDay({ ...r, programs });
  const days = [...byDay.keys()].map((k) => fromKey(k).getTime()).filter((t) => t <= now);

  const thisWeek = startOfWeek(now);
  const weeks = Array.from({ length: OVERVIEW_WEEKS }, () => 0);
  for (const t of days) {
    // Whole weeks back, by calendar date (a daylight-saving change doesn't shift a day).
    const back = Math.round((thisWeek - startOfWeek(t)) / (7 * 86400_000));
    if (back >= 0 && back < OVERVIEW_WEEKS) weeks[OVERVIEW_WEEKS - 1 - back]!++;
  }

  const states = new Map(live(r.states).map((s) => [s.programId, s]));
  const active = new Map<ProgramType, { name: string; at: number }>();
  for (const p of programs) {
    const s = states.get(p.id);
    if (effectiveState(p, s).status !== 'active') continue;
    const t = programType(p);
    const at = s?.updatedAt ?? 0;
    if ((active.get(t)?.at ?? -1) < at) active.set(t, { name: p.name, at });
  }

  return {
    lastTrained: days.length ? Math.max(...days) : undefined,
    weeks,
    active: PROGRAM_TYPES.flatMap((type) => {
      const a = active.get(type);
      return a ? [{ name: a.name, type }] : [];
    }),
  };
}

/** "today", "yesterday", "3 days ago", "2 weeks ago", or a date. */
export function sinceLabel(day: number, now: number): string {
  const today = new Date(now);
  const startToday = new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime();
  const n = Math.round((startToday - day) / 86400_000);
  if (n <= 0) return 'today';
  if (n === 1) return 'yesterday';
  if (n < 14) return `${n} days ago`;
  if (n < 60) return `${Math.floor(n / 7)} weeks ago`;
  return new Date(day).toLocaleDateString([], { month: 'short', day: 'numeric', year: 'numeric' });
}
