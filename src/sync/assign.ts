import { withoutSyncMark, type RecordKind } from '../db/db';
import { copyProgram, type ProgramSource } from '../domain/programCopy';
import { assignTransition, type AssignMode, type ProgramEntry } from '../domain/programState';
import type { BaseRecord, ID, ProgramState } from '../domain/types';
import type { PushRow, Remote } from './replicator';

/*
 * Assigning one program to several clients: a Program copy for each (domain/programCopy.ts), pushed
 * straight to that client's space. Each client is on their own: one that fails (gone from the
 * trainer, the server refusing, the connection dropping) is reported and the rest carry on, so the
 * trainer can retry just the failed ones. A few clients at a time.
 */

/** Rows per push: under push_records' 500, with room to spare. */
export const ASSIGN_BATCH = 400;
/** Clients assigned at once. */
const AT_ONCE = 4;

export interface AssignOpts {
  name: string;
  keepWeights: boolean;
  mode: AssignMode;
}

/** What the server side looks like to assigning: one remote per client space, and what each client is on. */
export interface AssignServer {
  remote: (space: ID) => Remote<RecordKind>;
  programsOf: (space: ID) => Promise<ProgramEntry[]>;
}

export interface AssignResult {
  /** Clients who got their copy. */
  ok: ID[];
  /** Clients who didn't, and why. Nothing of a failed copy shows: its program record goes last. */
  failed: { space: ID; error: string }[];
  /** Clients who got it as current because there was nothing to queue it after (mode 'next'). */
  promoted: ID[];
}

const message = (e: unknown) => {
  const m = e instanceof Error ? e.message : String(e);
  return /fetch|network|load failed/i.test(m) ? "couldn't reach the server" : m;
};

/** Gives each client their copy. Never throws for one client's failure; `onDone` hears about each as it finishes. */
export async function assignToSpaces(
  src: ProgramSource,
  spaces: readonly ID[],
  opts: AssignOpts & { now: () => number; newId: () => ID },
  server: AssignServer,
  onDone?: (space: ID, error?: string) => void,
): Promise<AssignResult> {
  const result: AssignResult = { ok: [], failed: [], promoted: [] };
  const one = async (space: ID) => {
    try {
      const promoted = await assignOne(src, space, opts, server);
      result.ok.push(space);
      if (promoted) result.promoted.push(space);
      onDone?.(space);
    } catch (e) {
      result.failed.push({ space, error: message(e) });
      onDone?.(space, message(e));
    }
  };
  for (let i = 0; i < spaces.length; i += AT_ONCE) await Promise.all(spaces.slice(i, i + AT_ONCE).map(one));
  // In the order asked, whatever order they finished in.
  const order = (a: ID, b: ID) => spaces.indexOf(a) - spaces.indexOf(b);
  result.ok.sort(order);
  result.promoted.sort(order);
  result.failed.sort((a, b) => order(a.space, b.space));
  return result;
}

/** One client's copy. Returns whether it became current for want of anything to queue it after. */
async function assignOne(src: ProgramSource, space: ID, opts: AssignOpts & { now: () => number; newId: () => ID }, server: AssignServer): Promise<boolean> {
  const copy = copyProgram(src, { name: opts.name, into: 'client', weights: opts.keepWeights ? 'keep' : 'clear', now: opts.now(), newId: opts.newId });
  // Copied rows carry this phone's "not synced yet" mark; it isn't part of a record.
  const row = (kind: RecordKind, data: BaseRecord): PushRow<RecordKind> => ({ kind, id: data.id, data: withoutSyncMark(data), updated_at: data.updatedAt });
  const rows = [
    ...copy.days.map((d) => row('days', d)),
    ...copy.exercises.map((e) => row('exercises', e)),
    ...copy.setPlans.map((p) => row('setPlans', p)),
    row('programs', copy.program),
  ];
  const theirs = opts.mode === 'inactive' ? [] : await server.programsOf(space);
  const assigned = assignTransition(theirs, copy.program, opts.mode);
  const t = opts.now();
  const old = new Map(theirs.map((e) => [e.program.id, e.state]));
  for (const w of assigned?.result.writes ?? []) {
    const previous = old.get(w.programId);
    const state: ProgramState = { id: previous?.id ?? w.programId, programId: w.programId, ...w.state, createdAt: previous?.createdAt ?? t, updatedAt: t };
    rows.push(row('programStates', state));
  }
  const remote = server.remote(space);
  for (let i = 0; i < rows.length; i += ASSIGN_BATCH) {
    const back = await remote.push(rows.slice(i, i + ASSIGN_BATCH));
    const refused = back.find((r) => r.refused);
    if (refused) throw new Error(`the server refused ${refused.kind} (${refused.refused})`);
  }
  return opts.mode === 'next' && assigned?.action.kind === 'makeCurrent';
}
