import { isOneOffs } from './oneOff';
import { dayHasWork, isDayComplete, type ProgramSnapshot } from './progress';
import type { Day, ID, Program, ProgramState, ProgramStatus, ProgramType } from './types';

/** In the order the workout tab shows them. */
export const PROGRAM_TYPES: readonly ProgramType[] = ['strength', 'cardio', 'mobility'];

export const programType = (p: Pick<Program, 'type'>): ProgramType => p.type ?? 'strength';

/**
 * What to call a day's type. A day is only ever strength or cardio, and in a mobility program
 * neither reads right, so there it goes by the program. (A third stored type would be refused by
 * phones that haven't updated, and they'd never pull those days again.)
 */
export const dayTypeLabel = (p: Pick<Program, 'type'>, d: Pick<Day, 'type'>): ProgramType => (programType(p) === 'mobility' ? 'mobility' : d.type);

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

// ---------- reading: the current program of each type, and the one queued next ----------

/** A program in a space with where it stands. */
export interface ProgramEntry extends EffectiveState {
  program: Program;
  /** When its state last changed (0 for a program that never had one). */
  stateAt: number;
  /** Its synced state record, if it has one. */
  state?: ProgramState;
}

/** The programs of a space (not templates, drafts, deleted ones or the hidden one of one-off workouts), each with its own state. */
export function entriesOf(programs: Program[], states: ProgramState[]): ProgramEntry[] {
  // Trainer reads arrive in revision order. Match IndexedDB and iPhone by
  // selecting the greatest live UTF-16 key regardless of delivery order.
  const byId = new Map<ID, ProgramState>();
  for (const state of states) {
    if (state.deletedAt !== undefined) continue;
    const previous = byId.get(state.programId);
    if (!previous || state.id > previous.id) byId.set(state.programId, state);
  }
  return programs
    .filter((p) => p.deletedAt === undefined && !p.isTemplate && !p.draft && !isOneOffs(p.id))
    .map((program) => {
      const state = byId.get(program.id);
      return { program, ...effectiveState(program, state), stateAt: state?.updatedAt ?? 0, state };
    });
}

export interface Lineup {
  type: ProgramType;
  current: ProgramEntry;
  /** Queued after the current one: it starts when that one ends. */
  next?: ProgramEntry;
}

/** Later state first; the same time (two phones in one millisecond) goes by id, so every phone agrees. */
const newer = (a: ProgramEntry, b: ProgramEntry) => a.stateAt > b.stateAt || (a.stateAt === b.stateAt && a.program.id > b.program.id);

/**
 * The current program of each type, and the one queued after it, in type order. Two phones can
 * each make a program current, or queue one, while offline: the one made current most recently
 * wins, and the one queued most recently wins. The others read as inactive (see resolved).
 */
export function lineup(entries: ProgramEntry[]): Lineup[] {
  const current = new Map<ProgramType, ProgramEntry>();
  for (const e of entries) {
    if (e.status !== 'active') continue;
    const t = programType(e.program);
    const c = current.get(t);
    if (!c || newer(e, c)) current.set(t, e);
  }
  return PROGRAM_TYPES.flatMap((type) => {
    const c = current.get(type);
    if (!c) return [];
    let next: ProgramEntry | undefined;
    for (const e of entries) if (e.status === 'next' && e.after === c.program.id && (!next || newer(e, next))) next = e;
    return [{ type, current: c, next }];
  });
}

/** The current programs, at most one per type, in type order. */
export const activeOf = (entries: ProgramEntry[]): ProgramEntry[] => lineup(entries).map((l) => l.current);

/** The lineup of one type, if it has a current program. */
export const lineupOf = (entries: ProgramEntry[], type: ProgramType): Lineup | undefined => lineup(entries).find((l) => l.type === type);

/**
 * Every entry as it reads: an "active" that isn't its type's current program, or a "next" that
 * isn't queued after a current one (or lost to a newer one), reads as inactive.
 */
export function resolved(entries: ProgramEntry[]): ProgramEntry[] {
  const keep = new Set(lineup(entries).flatMap((l) => [l.current, ...(l.next ? [l.next] : [])]));
  return entries.map((e) => ((e.status === 'active' || e.status === 'next') && !keep.has(e) ? { ...e, status: 'inactive', after: undefined, endedAt: undefined } : e));
}

// ---------- changing: what an action writes, and what it displaces ----------

export type ProgramAction =
  /** Make it the current program of its type ("make current", "start it now"). */
  | { kind: 'makeCurrent'; id: ID }
  /** Its type changes to `type` (written by the caller). If it's current, it takes over that type. */
  | { kind: 'changeType'; id: ID; type: ProgramType }
  /** Queue it after the current program of its type. */
  | { kind: 'queue'; id: ID }
  /** Take it out of the queue (or out of the way): inactive. */
  | { kind: 'unqueue'; id: ID }
  /** Finish it at `at`. If it was current, whatever is queued after it becomes current. */
  | { kind: 'end'; id: ID; at: number }
  /** Open an ended program again: current if its type has none, inactive otherwise. */
  | { kind: 'reopen'; id: ID };

export interface StateWrite {
  programId: ID;
  state: EffectiveState;
}

/** A program the action moves out of the way, to inactive. */
export interface Displaced {
  program: Program;
  type: ProgramType;
  /** It was the current program of its type, or queued after `after`. */
  was: 'current' | 'next';
  after?: Program;
}

export interface Transition {
  /** One per program, in order. Includes tidying: programs that already read as inactive (see resolved) get written so. */
  writes: StateWrite[];
  displaced: Displaced[];
  /** The program that became current because the one it was queued after ended. */
  started?: Program;
}

/** What `action` writes, given every program of the space with its state (as entriesOf gives them). */
export function transition(entries: ProgramEntry[], action: ProgramAction): Transition {
  const target = entries.find((e) => e.program.id === action.id);
  if (!target) throw new Error('program not found');
  const writes = new Map<ID, EffectiveState>();
  const displaced: Displaced[] = [];
  let started: Program | undefined;

  // Losers of a conflict already read as inactive; writing that down keeps them from coming back
  // when the winner moves on.
  const read = resolved(entries);
  entries.forEach((e, i) => {
    if (read[i]!.status !== e.status) writes.set(e.program.id, { status: 'inactive' });
  });

  const displace = (e: ProgramEntry, was: Displaced['was'], after?: ProgramEntry) => {
    writes.set(e.program.id, { status: 'inactive' });
    displaced.push({ program: e.program, type: programType(e.program), was, after: after?.program });
  };
  /** `target` becomes the current program of `type`; the current one and its queue step aside. */
  const takeOver = (type: ProgramType, others: ProgramEntry[]) => {
    const l = lineupOf(others, type);
    if (l && l.current !== target) {
      displace(l.current, 'current');
      if (l.next && l.next !== target) displace(l.next, 'next', l.current);
    }
    writes.set(target.program.id, { status: 'active' });
  };

  const type = programType(target.program);
  switch (action.kind) {
    case 'makeCurrent':
      takeOver(type, entries);
      break;
    case 'changeType': {
      // Only a current program carries its place over; the rest just change type.
      if (lineupOf(entries, type)?.current !== target) break;
      takeOver(action.type, entries.filter((e) => e !== target));
      break;
    }
    case 'queue': {
      const l = lineupOf(entries, type);
      if (!l) throw new Error('there is no active program to follow');
      if (l.current === target) throw new Error("that's the active program");
      if (l.next && l.next !== target) displace(l.next, 'next', l.current);
      writes.set(target.program.id, { status: 'next', after: l.current.program.id });
      break;
    }
    case 'unqueue':
      writes.set(target.program.id, { status: 'inactive' });
      break;
    case 'end': {
      const l = lineupOf(entries, type);
      writes.set(target.program.id, { status: 'ended', endedAt: action.at });
      if (l?.current === target && l.next) {
        writes.set(l.next.program.id, { status: 'active' });
        started = l.next.program;
      }
      break;
    }
    case 'reopen': {
      const l = lineupOf(entries, type);
      writes.set(target.program.id, { status: l && l.current !== target ? 'inactive' : 'active' });
      break;
    }
  }
  return { writes: [...writes].map(([programId, state]) => ({ programId, state })), displaced, started };
}

/** What happens to a program a trainer assigns, in the client's space. */
export type AssignMode = 'activate' | 'next' | 'inactive';

/**
 * Assigning `copy` into a client's space that holds `theirs`: the action it takes there (queueing
 * with nothing current of its type makes it current instead) and its transition. Nothing for
 * 'inactive': the copy waits with no state.
 */
export function assignTransition(theirs: ProgramEntry[], copy: Program, mode: AssignMode): { action: ProgramAction; result: Transition } | undefined {
  if (mode === 'inactive') return undefined;
  const entries = [...theirs.filter((e) => e.program.id !== copy.id), ...entriesOf([copy], [])];
  const action: ProgramAction = mode === 'next' && lineupOf(entries, programType(copy)) ? { kind: 'queue', id: copy.id } : { kind: 'makeCurrent', id: copy.id };
  return { action, result: transition(entries, action) };
}

/**
 * The displaced programs, one sentence each, for a confirm or a warning. `whose`: the person
 * they belong to ("Sam"), when it isn't you.
 */
export function displacedText(displaced: Displaced[], whose?: string): string[] {
  const of = whose ? `${whose}'s` : 'the';
  return displaced.map((d) =>
    d.was === 'current'
      ? `${d.program.name}, ${of} current ${d.type} program, moves to inactive with its logs.`
      : `${d.program.name}, queued after ${d.after?.name ?? 'it'}, moves to inactive.`,
  );
}

/** Every workout of the last week is logged (done or skipped): time to end it or add a cycle. */
export function isProgramComplete(s: ProgramSnapshot): boolean {
  const last = s.weeks;
  const days = s.days.filter((d) => dayHasWork(s, d.id, last));
  return days.length > 0 && days.every((d) => isDayComplete(s, d.id, last));
}
