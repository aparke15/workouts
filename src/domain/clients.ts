import { trainingByDay, fromKey, type Done, type TrainingInput } from './calendar';
import { isOneOffs } from './oneOff';
import { activeOf, entriesOf, lineup, programType, type ProgramEntry } from './programState';
import { countsAsWork } from './setTypes';
import { liveTraining } from './training';
import type { Day, Exercise, ExerciseNote, NoteReply, Program, ProgramState, ProgramType } from './types';

/*
 * A trainer's clients at a glance: for each client, when they last trained, how often over the
 * last few weeks, what they're on, and what needs the trainer's attention (flags). Worked out
 * from records read from each client's space; pure, so the same rules as the calendar apply (a
 * workout, or sets logged without one). Weeks run Sunday to Saturday in the trainer's local time.
 */

export const OVERVIEW_WEEKS = 4;
/** Planned days missed last week before a client is flagged. One is normal life. */
export const MISSED_DAYS = 2;
/** Weeks left (or fewer) for a program with nothing queued after it to be flagged as ending. */
export const ENDING_WEEKS = 1;
/** How far back a client's workout note still waits for an answer. */
export const NOTES_DAYS = 7;

/** Something a trainer may want to act on. `stalled` comes from phase 21 (passed in to flagsFor). */
export type ClientFlag =
  | { kind: 'missed'; missed: number; planned: number }
  | { kind: 'ending'; type: ProgramType; name: string; weeksLeft: number }
  | { kind: 'stalled'; exercises: string[] }
  | { kind: 'notes'; count: number };

export interface ClientSummary {
  /** Start of the last day with training, local time. */
  lastTrained?: number;
  /** Days trained in each of the last OVERVIEW_WEEKS weeks (Sunday to Saturday), oldest first; the last is this week. */
  weeks: number[];
  /** Current programs, one per type, in the workout tab's order. */
  active: { name: string; type: ProgramType }[];
  /** Planned days done in the last complete week, over programs current all that week. Missing: none were. */
  lastWeek?: { planned: number; done: number };
  flags: ClientFlag[];
}

export interface ClientRecords extends TrainingInput {
  programs: Program[];
  states: ProgramState[];
  days: Day[];
  exercises: Exercise[];
  /** The client's workout notes and the trainer's replies (recent ones are enough). */
  notes?: ExerciseNote[];
  replies?: NoteReply[];
}

const startOfWeek = (t: number): number => {
  const d = new Date(t);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() - d.getDay()).getTime();
};

/** The Sunday a week earlier, by calendar date (a daylight-saving change doesn't shift it). */
const weekBefore = (sunday: number): number => {
  const d = new Date(sunday);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() - 7).getTime();
};

/** A program's days that have something to do: live, with at least one live exercise that wasn't swapped out. */
export function plannedDays(r: Pick<ClientRecords, 'days' | 'exercises'>, programId: string): Day[] {
  const withWork = new Set(r.exercises.filter((e) => e.programId === programId && e.deletedAt === undefined && e.replacedById === undefined).map((e) => e.dayId));
  return r.days.filter((d) => d.programId === programId && d.deletedAt === undefined && withWork.has(d.id));
}

/** The programs that count for flags: current, and never the hidden one of one-off workouts. */
const currentPrograms = (r: ClientRecords): ProgramEntry[] => activeOf(entriesOf(r.programs, r.states)).filter((e) => !isOneOffs(e.program.id));

/**
 * The last complete week (Sunday to Saturday before this one): for each current program that was
 * already current when it began, its planned days, and how many of them were trained (each day of
 * each program week once, however often it was repeated; never more than planned). Summed.
 * Undefined when no program was current all that week.
 */
export function lastWeekAdherence(r: ClientRecords, now: number, byDay: Map<string, Done[]> = trainingByDay(r)): { planned: number; done: number } | undefined {
  const end = startOfWeek(now);
  const start = weekBefore(end);
  const inWeek: Done[] = [];
  for (const [k, done] of byDay) {
    const t = fromKey(k).getTime();
    if (t >= start && t < end) inWeek.push(...done);
  }
  let planned = 0;
  let done = 0;
  let any = false;
  for (const e of currentPrograms(r)) {
    if (e.stateAt >= start) continue; // made current partway through (or after): not a fair week
    const days = plannedDays(r, e.program.id);
    if (days.length === 0) continue;
    any = true;
    const ids = new Set(days.map((d) => d.id));
    const trained = new Set(inWeek.filter((d) => d.programId === e.program.id && ids.has(d.dayId)).map((d) => `${d.dayId}|${d.week}`));
    planned += days.length;
    done += Math.min(trained.size, days.length);
  }
  return any ? { planned, done } : undefined;
}

/**
 * Current programs with nothing queued after them that are about to run out: the latest week
 * trained (in the records read, the last few weeks) is within ENDING_WEEKS of the end.
 */
export function endingSoon(r: ClientRecords): Extract<ClientFlag, { kind: 'ending' }>[] {
  const { workouts, logs } = liveTraining(r.programs, r.workouts, r.logs);
  const out: Extract<ClientFlag, { kind: 'ending' }>[] = [];
  for (const l of lineup(entriesOf(r.programs, r.states))) {
    const p = l.current.program;
    if (l.next || isOneOffs(p.id)) continue;
    const weeks = [...workouts.filter((w) => w.programId === p.id).map((w) => w.week), ...logs.filter((x) => x.programId === p.id && x.done && countsAsWork(x.type)).map((x) => x.week)];
    const last = weeks.length ? Math.max(...weeks) : 0;
    const weeksLeft = p.weeks - last;
    if (last > 0 && weeksLeft <= ENDING_WEEKS) out.push({ kind: 'ending', type: programType(p), name: p.name, weeksLeft: Math.max(0, weeksLeft) });
  }
  return out;
}

/** Everything to flag about one client. `stalled` (phase 21) names lifts that stopped progressing. */
export function flagsFor(r: ClientRecords, now: number, stalled?: (r: ClientRecords) => string[], lastWeek = lastWeekAdherence(r, now)): ClientFlag[] {
  const flags: ClientFlag[] = [];
  if (lastWeek && lastWeek.planned - lastWeek.done >= MISSED_DAYS) flags.push({ kind: 'missed', missed: lastWeek.planned - lastWeek.done, planned: lastWeek.planned });
  flags.push(...endingSoon(r));
  const lifts = stalled?.(r) ?? [];
  if (lifts.length) flags.push({ kind: 'stalled', exercises: lifts });
  const count = notesToAnswer(r.notes ?? [], r.replies ?? [], r.programs, now);
  if (count) flags.push({ kind: 'notes', count });
  return flags;
}

/**
 * The client's workout notes from the last NOTES_DAYS days that wait for an answer: no reply yet,
 * or the note was changed after the reply. A deleted program's notes don't count.
 */
export function notesToAnswer(notes: readonly ExerciseNote[], replies: readonly NoteReply[], programs: readonly Pick<Program, 'id' | 'deletedAt'>[], now: number): number {
  const live = new Set(programs.filter((p) => p.deletedAt === undefined).map((p) => p.id));
  const answered = new Map(replies.filter((r) => r.deletedAt === undefined).map((r) => [`${r.exerciseId}:${r.week}`, r.updatedAt]));
  return notes.filter((n) => {
    if (n.deletedAt !== undefined || !n.text.trim() || !live.has(n.programId) || now - n.updatedAt > NOTES_DAYS * 86400_000) return false;
    const at = answered.get(`${n.exerciseId}:${n.week}`);
    return at === undefined || at < n.updatedAt;
  }).length;
}

/** How a flag reads on a client's card. */
export function flagText(f: ClientFlag): string {
  switch (f.kind) {
    case 'missed':
      return `missed ${f.missed} day${f.missed === 1 ? '' : 's'} last week`;
    case 'ending':
      return f.weeksLeft === 0 ? `${f.name} is in its last week, nothing queued` : `${f.name} ends in ${f.weeksLeft} week${f.weeksLeft === 1 ? '' : 's'}, nothing queued`;
    case 'stalled':
      return `${f.exercises.length} lift${f.exercises.length === 1 ? '' : 's'} stalled`;
    case 'notes':
      return `${f.count} note${f.count === 1 ? '' : 's'} to answer`;
  }
}

export function summarizeClient(r: ClientRecords, now: number, stalled?: (r: ClientRecords) => string[]): ClientSummary {
  const byDay = trainingByDay(r);
  const days = [...byDay.keys()].map((k) => fromKey(k).getTime()).filter((t) => t <= now);

  const thisWeek = startOfWeek(now);
  const weeks = Array.from({ length: OVERVIEW_WEEKS }, () => 0);
  for (const t of days) {
    // Whole weeks back, by calendar date (a daylight-saving change doesn't shift a day).
    const back = Math.round((thisWeek - startOfWeek(t)) / (7 * 86400_000));
    if (back >= 0 && back < OVERVIEW_WEEKS) weeks[OVERVIEW_WEEKS - 1 - back]!++;
  }

  const active = activeOf(entriesOf(r.programs, r.states)).map((e) => ({ name: e.program.name, type: programType(e.program) }));
  const lastWeek = lastWeekAdherence(r, now, byDay);

  return {
    lastTrained: days.length ? Math.max(...days) : undefined,
    weeks,
    active,
    lastWeek,
    flags: flagsFor(r, now, stalled, lastWeek),
  };
}

/** Rows with a summary, most flags first, then the quietest (longest since training), then by name. */
export function sortNeedsAttention<T extends { name: string; summary?: Pick<ClientSummary, 'flags' | 'lastTrained'> }>(rows: readonly T[]): T[] {
  return [...rows].sort(
    (a, b) =>
      (b.summary?.flags.length ?? 0) - (a.summary?.flags.length ?? 0) ||
      (a.summary?.lastTrained ?? 0) - (b.summary?.lastTrained ?? 0) ||
      a.name.localeCompare(b.name),
  );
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
