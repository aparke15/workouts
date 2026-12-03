import type { RecordKind } from './db';
import { isValidRecord } from '../domain/validate';
import { db, newId, now, withoutSyncMark } from './db';
import { tx } from './repo';
import { planIdFor } from '../domain/ids';
import type { Day, Exercise, ID, Program, SetLog, SetPlan } from '../domain/types';

export const EXPORT_FORMAT = 'liftlog';
export const EXPORT_VERSION = 1;

export interface ProgramExport {
  format: typeof EXPORT_FORMAT;
  version: typeof EXPORT_VERSION;
  exportedAt: string;
  program: Program;
  days: Day[];
  exercises: Exercise[];
  setPlans: SetPlan[];
  setLogs: SetLog[];
}

/** Everything about one program, including archived records and logs. */
export async function exportProgram(programId: ID): Promise<ProgramExport> {
  const program = await db.programs.get(programId);
  if (!program) throw new Error('program not found');
  return {
    format: EXPORT_FORMAT,
    version: EXPORT_VERSION,
    exportedAt: new Date().toISOString(),
    program: withoutSyncMark(program),
    days: (await db.days.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    exercises: (await db.exercises.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    setPlans: (await db.setPlans.where('programId').equals(programId).toArray()).map(withoutSyncMark),
    setLogs: (await db.setLogs.where('programId').equals(programId).toArray()).map(withoutSyncMark),
  };
}

export function downloadJson(filename: string, data: unknown): void {
  downloadText(filename, JSON.stringify(data, null, 2), 'application/json');
}

export function downloadText(filename: string, text: string, type: string): void {
  const blob = new Blob([text], { type });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

// ---------- validation (hand-rolled to keep deps minimal) ----------

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === 'object' && v !== null && !Array.isArray(v);
const isStr = (v: unknown): v is string => typeof v === 'string';
const isNum = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);
const optNum = (v: unknown) => v === undefined || isNum(v);
const oneOf = <T extends string>(v: unknown, opts: readonly T[]): v is T => isStr(v) && (opts as readonly string[]).includes(v);

class ImportError extends Error {}

function check(cond: boolean, what: string): asserts cond {
  if (!cond) throw new ImportError(`invalid file: ${what}`);
}

function base(o: Obj, what: string) {
  check(isStr(o['id']) && isNum(o['createdAt']) && isNum(o['updatedAt']) && optNum(o['deletedAt']), `${what} id/timestamps`);
}

function arr(o: Obj, key: string): Obj[] {
  const v = o[key];
  check(Array.isArray(v) && v.every(isObj), key);
  return v as Obj[];
}

export function parseExport(raw: unknown): ProgramExport {
  check(isObj(raw), 'not an object');
  check(raw['format'] === EXPORT_FORMAT, 'not a workout guy export');
  check(raw['version'] === EXPORT_VERSION, `unsupported version ${String(raw['version'])}`);
  const p = raw['program'];
  check(isObj(p), 'program');
  base(p, 'program');
  check(isStr(p['name']) && isNum(p['weeks']) && p['weeks'] >= 1 && typeof p['isTemplate'] === 'boolean' && optNum(p['endedAt']) && (p['draft'] === undefined || typeof p['draft'] === 'boolean') && (p['type'] === undefined || oneOf(p['type'], ['strength', 'cardio', 'mobility'] as const)), 'program fields');

  const days = arr(raw, 'days');
  for (const d of days) {
    base(d, 'day');
    check(isStr(d['programId']) && isStr(d['name']) && isNum(d['order']) && oneOf(d['type'], ['strength', 'cardio'] as const), 'day fields');
  }
  const exercises = arr(raw, 'exercises');
  for (const e of exercises) {
    base(e, 'exercise');
    const prog = e['progression'];
    check(
      isStr(e['dayId']) && isStr(e['name']) && isNum(e['order']) && oneOf(e['metric'], ['weight_reps', 'time', 'reps_only'] as const) &&
        isStr(e['repRange']) && isNum(e['defaultSets']) && optNum(e['startWeight']) && isNum(e['restSeconds']) &&
        isObj(e['weekSetCounts']) && isNum(e['activeFromWeek']) && optNum(e['activeUntilWeek']) &&
        isObj(prog) && oneOf(prog['type'], ['none', 'fixed_increment', 'double_progression'] as const) && isNum(prog['increment']) && oneOf(prog['unit'], ['lb', 'kg'] as const),
      `exercise "${String(e['name'])}"`,
    );
  }
  const setPlans = arr(raw, 'setPlans');
  for (const s of setPlans) {
    base(s, 'set plan');
    check(isStr(s['exerciseId']) && isNum(s['week']) && isNum(s['setNumber']) && optNum(s['goalWeight']) && optNum(s['goalReps']) && optNum(s['goalTime']), 'set plan fields');
    const o = s['override'];
    check(o === undefined || (isObj(o) && typeof o['propagate'] === 'boolean' && optNum(o['weight']) && optNum(o['reps']) && optNum(o['time'])), 'set plan override');
  }
  const setLogs = arr(raw, 'setLogs');
  for (const l of setLogs) {
    base(l, 'set log');
    check(isStr(l['setPlanId']) && isStr(l['exerciseId']) && isNum(l['week']) && isNum(l['date']) && typeof l['done'] === 'boolean', 'set log fields');
    check(optNum(l['actualWeight']) && optNum(l['actualReps']) && optNum(l['actualTime']), 'set log values');
  }
  // Then every record against the same limits as synced ones (no billion-week programs).
  const groups: [RecordKind, Obj[]][] = [['programs', [p]], ['days', days], ['exercises', exercises], ['setPlans', setPlans], ['setLogs', setLogs]];
  for (const [kind, rows] of groups) for (const r of rows) check(isValidRecord(kind, r), `a ${kind.replace(/s$/, '')} has values out of range`);
  return raw as unknown as ProgramExport;
}

/** Imports as a brand-new program (fresh ids), so importing twice never clobbers anything. */
export async function importProgram(data: ProgramExport): Promise<ID> {
  return tx(async () => {
    const ids = new Map<ID, ID>();
    const map = (old: ID): ID => {
      let n = ids.get(old);
      if (!n) ids.set(old, (n = newId()));
      return n;
    };
    const t = now();
    const programId = map(data.program.id);
    // An imported program is a finished one, never a draft.
    const { draft: _draft, ...program } = data.program;
    await db.programs.add({ ...program, id: programId, createdAt: t, updatedAt: t });
    await db.days.bulkAdd(data.days.map((d) => ({ ...d, id: map(d.id), programId, updatedAt: t })));
    await db.exercises.bulkAdd(
      data.exercises.map((e) => ({ ...e, id: map(e.id), programId, dayId: map(e.dayId), replacedById: e.replacedById ? map(e.replacedById) : undefined, updatedAt: t })),
    );
    // Slot-derived plan ids, except where older data has two plans for one slot (e.g. a removed one).
    const taken = new Set<ID>();
    for (const s of [...data.setPlans].sort((x, y) => Number(x.deletedAt !== undefined) - Number(y.deletedAt !== undefined))) {
      const slot = planIdFor(map(s.exerciseId), s.week, s.setNumber);
      ids.set(s.id, taken.has(slot) ? newId() : slot);
      taken.add(slot);
    }
    await db.setPlans.bulkAdd(data.setPlans.map((s) => ({ ...s, id: map(s.id), programId, exerciseId: map(s.exerciseId), updatedAt: t })));
    await db.setLogs.bulkAdd(
      data.setLogs.map((l) => ({ ...l, id: map(l.id), programId, exerciseId: map(l.exerciseId), setPlanId: map(l.setPlanId), updatedAt: t })),
    );
    return programId;
  });
}

export { ImportError };
