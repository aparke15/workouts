import type { RecordKind } from '../db/db';
import { entriesOf, type ProgramEntry } from '../domain/programState';
import { isValidAccountRecord, isValidRecord } from '../domain/validate';
import type { BodyEntry, Day, Exercise, ExerciseNote, ID, NoteReply, Program, ProgramState, SetLog, Workout } from '../domain/types';
import type { RemoteRow } from './replicator';

/*
 * What a trainer reads of each client's space, and of what the client shares with them
 * (GLOSSARY: Trainer view), without loading the space. The caller says which spaces; nothing
 * here looks at sync status, the space on show or whether the phone is online.
 */

/** The server, bound to the signed-in account: raw rows, unchecked. */
export interface TrainerServer {
  /** A space's records of these kinds; with `since`, only those changed after it. */
  spaceRecords(space: ID, kinds: RecordKind[], since?: number): Promise<RemoteRow<RecordKind>[]>;
  /** The client's body weight entries in this space, if they share them (else none). */
  sharedBodyEntries(space: ID): Promise<{ id: string; data: unknown }[]>;
  /** Every client who shares check-ins, with theirs for weeks from `since`; one sharing none comes back once with no id. */
  sharedCheckIns(since: string): Promise<{ space_id: ID; id: string | null; data: unknown }[]>;
}

interface ByKind {
  programs: Program[];
  programStates: ProgramState[];
  days: Day[];
  exercises: Exercise[];
  workouts: Workout[];
  setLogs: SetLog[];
  exerciseNotes: ExerciseNote[];
  noteReplies: NoteReply[];
}

/** Each row checked once; the sane ones, typed, by kind. */
function byKind(rows: RemoteRow<RecordKind>[]): ByKind {
  const out: ByKind = { programs: [], programStates: [], days: [], exercises: [], workouts: [], setLogs: [], exerciseNotes: [], noteReplies: [] };
  for (const r of rows) {
    if (!(r.kind in out) || !isValidRecord(r.kind, r.data)) continue;
    (out[r.kind as keyof ByKind] as unknown[]).push(r.data);
  }
  return out;
}

export function trainerView(server: TrainerServer) {
  return {
    /** Every program in a client's space with its state (see entriesOf). */
    async programs(space: ID): Promise<ProgramEntry[]> {
      const k = byKind(await server.spaceRecords(space, ['programs', 'programStates']));
      return entriesOf(k.programs, k.programStates);
    },

    /** The client's weigh-ins, if they share them with you; otherwise none. */
    async bodyEntries(space: ID): Promise<BodyEntry[]> {
      return (await server.sharedBodyEntries(space)).map((r) => r.data).filter((d): d is BodyEntry => isValidAccountRecord('bodyEntries', d));
    },
  };
}

export type TrainerView = ReturnType<typeof trainerView>;
