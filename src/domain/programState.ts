import { dayHasWork, isDayComplete, type ProgramSnapshot } from './progress';
import type { ID, Program, ProgramState, ProgramStatus, ProgramType } from './types';

/** In the order the workout tab shows them. */
export const PROGRAM_TYPES: readonly ProgramType[] = ['strength', 'cardio', 'mobility'];

export const programType = (p: Pick<Program, 'type'>): ProgramType => p.type ?? 'strength';

export interface EffectiveState {
  status: ProgramStatus;
  /** For 'next': the program it follows. */
  after?: ID;
  /** For 'ended'. */
  endedAt?: number;
}

/**
 * Where a program stands: its synced state, or, for a program from before states existed, ended
 * if it has `endedAt` and inactive otherwise.
 */
export function effectiveState(p: Program, s: ProgramState | undefined): EffectiveState {
  if (s && s.deletedAt === undefined) return { status: s.status, after: s.after, endedAt: s.status === 'ended' ? (s.endedAt ?? s.updatedAt) : undefined };
  return p.endedAt !== undefined ? { status: 'ended', endedAt: p.endedAt } : { status: 'inactive' };
}

/** Every workout of the last week is logged (done or skipped): time to end it or add a cycle. */
export function isProgramComplete(s: ProgramSnapshot): boolean {
  const last = s.weeks;
  const days = s.days.filter((d) => dayHasWork(s, d.id, last));
  return days.length > 0 && days.every((d) => isDayComplete(s, d.id, last));
}
