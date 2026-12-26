import type { KindRows } from '../domain/backup';
import { deviceCopy, deviceCopyName } from '../domain/deviceCopy';
import { EXPORT_FORMAT, EXPORT_VERSION, EXPORTED_KINDS, type ImportRecords } from '../domain/programImport';
import { activeOf, effectiveState, entriesOf, programType } from '../domain/programState';
import type { BaseRecord, Day, Exercise, ExerciseNote, ID, NoteReply, Program, ProgramState, SetLog, SetPlan, Workout } from '../domain/types';
import { programOf } from '../domain/kinds';
import { RECORD_KINDS, newId, now, withoutSyncMark, type LiftDB, type RecordKind, type Staged } from './db';
import { saveSession, storedSession } from './workout';

/*
 * "Keep both copies", for a first load whose goal review can't be settled (restoredGoals.ts): the
 * phone's version of each program becomes a device copy (domain/deviceCopy.ts) and the server's
 * version takes the program's place. Runs in the transaction that ends the load, or not at all.
 */

type Rows = KindRows<RecordKind>;

async function programRows(d: LiftDB, id: ID): Promise<Rows> {
  const out: Rows = {};
  for (const k of RECORD_KINDS) {
    const rows = await d.recordTable(k).where(k === 'programs' ? 'id' : 'programId').equals(id).toArray();
    out[k] = rows.map(withoutSyncMark);
  }
  return out;
}

export interface DeviceVersion {
  id: ID;
  /** What the copy will be called. */
  copyName: string;
  rows: Rows;
}

/**
 * This phone's version of `programs`, and of any other program that a record moved to or from on
 * one side only: taking the server's version of one would otherwise take a record from the other.
 */
export async function deviceVersions(d: LiftDB, programs: Iterable<ID>, staged: readonly Staged[]): Promise<DeviceVersion[]> {
  const ids = new Set(programs);
  const moved: [ID, ID][] = [];
  for (const kind of RECORD_KINDS) {
    const rows = staged.filter((r) => r.kind === kind);
    const locals = await d.recordTable(kind).bulkGet(rows.map((r) => r.id));
    rows.forEach((r, i) => {
      const [a, b] = [locals[i] && programOf(kind, locals[i]), programOf(kind, r.data)];
      if (a !== undefined && b !== undefined && a !== b) moved.push([a, b]);
    });
  }
  for (let size = 0; size !== ids.size; ) {
    size = ids.size;
    for (const [a, b] of moved) if (ids.has(a) || ids.has(b)) ids.add(a).add(b);
  }
  const out: DeviceVersion[] = [];
  for (const id of [...ids].sort()) {
    const rows = await programRows(d, id);
    if (!EXPORTED_KINDS.some((k) => rows[k]?.length)) continue;
    out.push({ id, copyName: deviceCopyName(programFor(id, rows, staged).name, now()), rows });
  }
  return out;
}

/** The phone's program record. With only its records here, the server's; with neither, a stand-in to hold them. */
function programFor(id: ID, rows: Rows, staged: readonly Staged[]): Program {
  const found = [rows.programs?.[0], staged.find((r) => r.kind === 'programs' && r.id === id)?.data] as (Program | undefined)[];
  // A deletion marker from a deleted account has only its ids.
  const named = found.find((p) => typeof p?.name === 'string');
  return named ?? { id, name: 'program', weeks: Math.max(1, ...((rows.setPlans ?? []) as SetPlan[]).map((p) => p.week)), notes: '', isTemplate: false, createdAt: now(), updatedAt: now() };
}

/** Saves `versions` as device copies and clears the way for the server's rows. Call inside syncWrite, before they merge. */
export async function keepDeviceVersions(d: LiftDB, versions: readonly DeviceVersion[], staged: readonly Staged[]): Promise<void> {
  const at = now();
  const served = <T extends BaseRecord>(kind: RecordKind) => staged.filter((r) => r.kind === kind).map((r) => r.data as T);
  const session = await storedSession(d);
  for (const { id, rows } of versions) {
    const list = <T extends BaseRecord>(kind: RecordKind) => (rows[kind] ?? []) as T[];
    const program = programFor(id, rows, staged);
    // The copy has no state of its own, so it's inactive; one ended here stays ended, its goals as they were.
    const state = list<ProgramState>('programStates').filter((s) => s.deletedAt === undefined).sort((a, b) => (a.id < b.id ? 1 : -1))[0];
    const data = {
      format: EXPORT_FORMAT, version: EXPORT_VERSION, exportedAt: '',
      program: { ...program, endedAt: effectiveState(program, state).endedAt },
      days: list<Day>('days'),
      exercises: list<Exercise>('exercises'),
      setPlans: list<SetPlan>('setPlans'),
      setLogs: list<SetLog>('setLogs'),
      exerciseNotes: list<ExerciseNote>('exerciseNotes'),
      noteReplies: list<NoteReply>('noteReplies'),
      workouts: list<Workout>('workouts'),
    } as const;
    const copy = deviceCopy(data, served<SetLog>('setLogs').filter((l) => l.programId === id), { newId, now: at });
    await store(d, copy);
    for (const k of RECORD_KINDS) await d.recordTable(k).where(k === 'programs' ? 'id' : 'programId').equals(id).delete();
    // A workout running on this version carries on in the copy, where its sets now are.
    const day = data.days.findIndex((x) => x.id === session?.dayId);
    if (session?.programId === id && day >= 0) await saveSession({ ...session, programId: copy.program.id, dayId: copy.days[day]!.id }, d);
  }
  await keepServerStates(d, served<Program>('programs'), served<ProgramState>('programStates'));
}

async function store(d: LiftDB, copy: ImportRecords): Promise<void> {
  const { program, ...rest } = copy;
  const byKind: Rows = { programs: [program], ...rest };
  // Writes in syncWrite are clean: these still have to go up.
  for (const k of RECORD_KINDS) await d.recordTable(k).bulkAdd((byKind[k] ?? []).map((r) => ({ ...r, dirty: 1 })));
}

/**
 * The server's choice of current programs stands: its states replace the phone's, and a program
 * made current or queued here stays so only where the server has no current one of its type.
 */
async function keepServerStates(d: LiftDB, programs: Program[], states: ProgramState[]): Promise<void> {
  const types = new Set(activeOf(entriesOf(programs, states)).map((e) => programType(e.program)));
  const ids = new Set(states.map((s) => s.id));
  const stated = new Set(states.filter((s) => s.deletedAt === undefined).map((s) => s.programId));
  for (const s of await d.programStates.toArray()) {
    const p = await d.programs.get(s.programId);
    const competes = (s.status === 'active' || s.status === 'next') && p !== undefined && types.has(programType(p));
    if (ids.has(s.id) || stated.has(s.programId) || competes) await d.programStates.delete(s.id);
  }
}
