import { withoutSyncMark, type RecordKind } from '../db/db';
import { copyProgram, type CopyRecords, type ProgramSource } from '../domain/programCopy';
import { assignTransition, resolved, type AssignMode, type ProgramEntry } from '../domain/programState';
import type { BaseRecord, ID, ProgramState } from '../domain/types';
import type { PushRow, Remote, RemoteRow } from './replicator';

/*
 * Assigning one program to several clients: a Program copy for each (domain/programCopy.ts), pushed
 * straight to that client's space. Each client is on their own: one that fails (gone from the
 * trainer, the server refusing, the connection dropping) is reported and the rest carry on, so the
 * trainer can retry just the failed ones. A few clients at a time.
 *
 * A failure can hide a copy that landed: the server saved it and the reply was lost. So each copy is
 * remembered until its client confirms it, and a retry sends the same records again, which the
 * server's newest-wins rule makes safe, instead of making a second copy.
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

/** Copies sent without a confirmed answer, by client and what was copied (see copyKey). The caller keeps it between tries. */
export type UnconfirmedCopies = Map<string, CopyRecords>;

export interface AssignResult {
  /** Clients who got their copy. */
  ok: ID[];
  /**
   * Clients who didn't, or whose answer never came, and why. A copy cut off partway doesn't show
   * (its program record goes last), but one whose answer was lost may.
   */
  failed: { space: ID; error: string }[];
  /** Clients who got it as current because there was nothing to queue it after (mode 'next'). */
  promoted: ID[];
}

const message = (e: unknown) => {
  const m = e instanceof Error ? e.message : String(e);
  return /fetch|network|load failed/i.test(m) ? "couldn't reach the server" : m;
};

type SpacesOpts = AssignOpts & { now: () => number; newId: () => ID; unconfirmed: UnconfirmedCopies };

/** Everything a client's copy is made of, apart from its ids and times: the same for a retry, different once the program, name or weights change. */
function copyKey(src: ProgramSource, opts: AssignOpts): string {
  let n = 0;
  const { program, days, exercises, setPlans } = copyProgram(src, { name: opts.name, into: 'client', weights: opts.keepWeights ? 'keep' : 'clear', now: 0, newId: () => `${n++}` });
  // Field order and the sync mark can change when the trainer's own phone syncs.
  const plain = (r: BaseRecord) => Object.entries(withoutSyncMark(r)).sort(([a], [b]) => (a < b ? -1 : 1));
  return JSON.stringify([src.program.id, [program, ...days, ...exercises, ...setPlans].map(plain)]);
}

/** Gives each client their copy. Never throws for one client's failure; `onDone` hears about each as it finishes. */
export async function assignToSpaces(
  src: ProgramSource,
  spaces: readonly ID[],
  opts: SpacesOpts,
  server: AssignServer,
  onDone?: (space: ID, error?: string) => void,
): Promise<AssignResult> {
  const result: AssignResult = { ok: [], failed: [], promoted: [] };
  const key = copyKey(src, opts);
  const one = async (space: ID) => {
    try {
      const promoted = await assignOne(src, space, `${space} ${key}`, opts, server);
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
async function assignOne(src: ProgramSource, space: ID, key: string, opts: SpacesOpts, server: AssignServer): Promise<boolean> {
  const { mode, unconfirmed } = opts;
  const remote = server.remote(space);
  /** Sends the rows and returns the stored winner of each that lost. */
  const send = async (rows: PushRow<RecordKind>[]): Promise<RemoteRow<RecordKind>[]> => {
    const lost: RemoteRow<RecordKind>[] = [];
    for (let i = 0; i < rows.length; i += ASSIGN_BATCH) {
      const back = await remote.push(rows.slice(i, i + ASSIGN_BATCH));
      const refused = back.find((r) => r.refused);
      if (refused) throw new Error(`the server refused ${refused.kind} (${refused.refused})`);
      lost.push(...back);
    }
    return lost;
  };
  const fresh = (): CopyRecords => {
    const made = copyProgram(src, { name: opts.name, into: 'client', weights: opts.keepWeights ? 'keep' : 'clear', now: opts.now(), newId: opts.newId });
    unconfirmed.set(key, made);
    return made;
  };

  const earlier = unconfirmed.get(key);
  let copy = earlier ?? fresh();
  let landed = false;
  if (earlier) {
    // Whatever arrived last time stays as it is, with any change made to it since; the rest arrives now.
    const lost = await send(copyRows(copy));
    landed = !lost.some((r) => r.kind === 'programs' && r.id === earlier.program.id && r.data.deletedAt !== undefined);
    // It arrived and was deleted since: this is a new copy.
    if (!landed) copy = fresh();
  }

  const theirs = mode === 'inactive' ? [] : await server.programsOf(space);
  // A retry may find the copy already where it should be. Working it out again could move it, or
  // displace something: one that became current for want of a program to follow would replace itself.
  const status = landed ? resolved(theirs).find((e) => e.program.id === copy.program.id)?.status : undefined;
  if (status === 'active' || (status === 'next' && mode === 'next')) {
    unconfirmed.delete(key);
    return mode === 'next' && status === 'active';
  }

  const assigned = assignTransition(theirs, copy.program, mode);
  const t = opts.now();
  const old = new Map(theirs.map((e) => [e.program.id, e.state]));
  const states = (assigned?.result.writes ?? []).map((w) => {
    const previous = old.get(w.programId);
    const state: ProgramState = { id: previous?.id ?? w.programId, programId: w.programId, ...w.state, createdAt: previous?.createdAt ?? t, updatedAt: t };
    return row('programStates', state);
  });
  await send(landed ? states : [...copyRows(copy), ...states]);
  unconfirmed.delete(key);
  return mode === 'next' && assigned?.action.kind === 'makeCurrent';
}

// Copied rows carry this phone's "not synced yet" mark; it isn't part of a record.
const row = (kind: RecordKind, data: BaseRecord): PushRow<RecordKind> => ({ kind, id: data.id, data: withoutSyncMark(data), updated_at: data.updatedAt });

const copyRows = (copy: CopyRecords): PushRow<RecordKind>[] => [
  ...copy.days.map((d) => row('days', d)),
  ...copy.exercises.map((e) => row('exercises', e)),
  ...copy.setPlans.map((p) => row('setPlans', p)),
  row('programs', copy.program),
];
