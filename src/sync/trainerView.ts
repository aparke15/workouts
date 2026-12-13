import type { RecordKind } from '../db/db';
import { entriesOf, type ProgramEntry } from '../domain/programState';
import { isValidAccountRecord, isValidRecord } from '../domain/validate';
import type { BodyEntry, CheckIn, Day, Exercise, ExerciseNote, ID, NoteReply, Program, ProgramState, SetLog, Workout } from '../domain/types';
import { OVERVIEW_WEEKS, summarizeClient, type ClientSummary } from '../domain/clients';
import { latestCheckIn, previousWeekKey, weekStartKey } from '../domain/checkIns';
import type { RemoteRow } from './replicator';
import type { SpaceInfo } from './status';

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

/** One card of the clients overview (GLOSSARY: Client overview). */
export interface ClientOverview {
  space: SpaceInfo;
  /** Missing if their space couldn't be read. */
  summary?: ClientSummary;
  /** This week's check-in, else last week's. 'not shared': the client doesn't share check-ins with you. Missing: couldn't tell. */
  checkIn?: { c: CheckIn; thisWeek: boolean } | 'none' | 'not shared';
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
  /** Every client's shared check-ins from the last two weeks, by space, in one call. Clients missing from the map don't share. */
  async function checkInsBySpace(now: number): Promise<Map<ID, CheckIn[]>> {
    const out = new Map<ID, CheckIn[]>();
    for (const r of await server.sharedCheckIns(previousWeekKey(weekStartKey(now)))) {
      const list = out.get(r.space_id) ?? [];
      if (r.id !== null && isValidAccountRecord('checkIns', r.data)) list.push(r.data as CheckIn);
      out.set(r.space_id, list);
    }
    return out;
  }

  /** One client's space (programs, plus the last few weeks of training) summed up; without a summary if it can't be read. */
  async function card(space: SpaceInfo, now: number): Promise<ClientOverview> {
    const since = now - (OVERVIEW_WEEKS + 1) * 7 * 86400_000;
    try {
      const [plan, recent] = await Promise.all([
        server.spaceRecords(space.id, ['programs', 'programStates', 'days', 'exercises']),
        server.spaceRecords(space.id, ['workouts', 'setLogs', 'exerciseNotes', 'noteReplies'], since),
      ]);
      const k = byKind([...plan, ...recent]);
      const summary = summarizeClient(
        { programs: k.programs, states: k.programStates, days: k.days, exercises: k.exercises, workouts: k.workouts, logs: k.setLogs, notes: k.exerciseNotes, replies: k.noteReplies },
        now,
      );
      return { space, summary };
    } catch {
      return { space };
    }
  }

  return {
    /**
     * Each of these clients at a glance, read without loading their spaces, all at once (an
     * account has at most 50). `onCard` hears of each as soon as it's complete; the result is in
     * the order of `spaces`. A client whose space can't be read comes back without a summary; if
     * check-ins can't be read, every card goes without one.
     */
    async overview(spaces: SpaceInfo[], now: number, onCard?: (card: ClientOverview) => void): Promise<ClientOverview[]> {
      const checkIns = checkInsBySpace(now).catch((e: unknown) => {
        console.warn('check-ins unavailable', e);
        return undefined;
      });
      const withCheckIn = (o: ClientOverview, shared: Map<ID, CheckIn[]>): ClientOverview => {
        const list = shared.get(o.space.id);
        return { ...o, checkIn: list === undefined ? 'not shared' : (latestCheckIn(list, now) ?? 'none') };
      };
      return Promise.all(
        spaces.map(async (space) => {
          const [summed, shared] = await Promise.all([card(space, now), checkIns]);
          const whole = shared ? withCheckIn(summed, shared) : summed;
          onCard?.(whole);
          return whole;
        }),
      );
    },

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
