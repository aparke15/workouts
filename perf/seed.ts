/*
 * Synthetic data for the measurements: a trainer with client spaces, each with months of programs,
 * set plans and logs, made with the app's own goal rules (generatePlans), week by week, so a phone
 * that pulls a space finds nothing to regenerate. Random but repeatable. Nothing here is real.
 */
import { readFileSync } from 'node:fs';
import { generatePlans } from '../src/domain/goals';
import { checkInIdFor, exerciseNoteIdFor, planIdFor } from '../src/domain/ids';
import { frozenWeeksFor } from '../src/domain/progress';
import type { BaseRecord, CheckIn, Day, Exercise, Program, SetLog, SetPlan } from '../src/domain/types';
import type { RecordKind } from '../src/domain/kinds';

export interface Row {
  kind: RecordKind;
  data: BaseRecord;
}

const DAY = 86400_000;
const WEEK = 7 * DAY;
/** How many clients the trainer has (PERF_CLIENTS=50 is the most an account can have). */
export const CLIENTS = Number(process.env['PERF_CLIENTS'] ?? 15);

function prng(seed: number) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
type Rand = ReturnType<typeof prng>;
const uuid = (r: Rand) => 'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, () => Math.floor(r() * 16).toString(16));

const library = (JSON.parse(readFileSync(new URL('../src/data/exercises/exercises.json', import.meta.url), 'utf8')) as { exercises: { name: string; metric: string; muscles: string[] }[] }).exercises;
const LIFTS = library.filter((e) => e.metric === 'weight_reps');

interface Shape {
  /** Weeks per program, oldest first; the last one is the current program. */
  blocks: number[];
  /** Weeks done of the current program. */
  into: number;
  days: number;
  exercises: number;
}

/** What each client's space holds. Client 1 is new, 14 and 15 have trained for a year or more. */
export function shapeOf(client: number): Shape {
  if (client === 1) return { blocks: [6], into: 2, days: 3, exercises: 5 };
  if (client === 14 || client === 15) return { blocks: [8, 8, 8, 8, 8, 8, 8], into: 4, days: 5, exercises: 6 };
  return { blocks: client % 3 === 0 ? [8, 8, 8] : [8, 8, 8, 8], into: 3 + (client % 3), days: 3 + (client % 3 ? 1 : 0), exercises: 6 };
}

/** `structure` is what the trainer wrote, `training` what the client did (they're pushed by each). */
export function spaceRows(label: string, seed: number, shape: Shape, now: number): { structure: Row[]; training: Row[] } {
  const r = prng(seed);
  const structure: Row[] = [];
  const training: Row[] = [];
  const weeksDone = shape.blocks.slice(0, -1).reduce((a, b) => a + b, 0) + shape.into;
  const today = new Date(now);
  // The Monday of the current week, less the weeks trained so far.
  const monday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - ((today.getDay() + 6) % 7)).getTime();
  let start = monday - weeksDone * WEEK;
  const lifts = Array.from({ length: shape.days * shape.exercises }, (_, i) => LIFTS[(seed * 31 + i * 17) % LIFTS.length]!);

  shape.blocks.forEach((weeks, b) => {
    const last = b === shape.blocks.length - 1;
    const made = start - 3 * DAY;
    const program: Program = { id: uuid(r), createdAt: made, updatedAt: made, name: `${label} block ${b + 1}`, weeks, isTemplate: false, notes: 'synthetic program for measurements' };
    structure.push({ kind: 'programs', data: program });
    const days: Day[] = Array.from({ length: shape.days }, (_, d) => ({ id: uuid(r), createdAt: made, updatedAt: made, programId: program.id, name: `day ${d + 1}`, order: d, type: 'strength' as const }));
    const exercises: Exercise[] = days.flatMap((day, d) =>
      Array.from({ length: shape.exercises }, (_, i): Exercise => ({
        id: uuid(r), createdAt: made, updatedAt: made, programId: program.id, dayId: day.id, order: i,
        name: lifts[d * shape.exercises + i]!.name, metric: 'weight_reps', repRange: i < 2 ? '6-8' : '8-12', defaultSets: i < 2 ? 4 : 3,
        startWeight: 45 + 5 * Math.floor(r() * 30), progression: { type: 'double_progression', increment: 5, unit: 'lb' }, restSeconds: 90, weekSetCounts: {}, activeFromWeek: 1,
      })),
    );
    for (const d of days) structure.push({ kind: 'days', data: d });
    for (const e of exercises) structure.push({ kind: 'exercises', data: e });

    const plans = new Map<string, SetPlan>();
    const logs: SetLog[] = [];
    const regenerate = (currentWeek: number, at: number) => {
      for (const ex of exercises) {
        const mine = logs.filter((l) => l.exerciseId === ex.id);
        const out = generatePlans({ exercise: ex, programWeeks: weeks, plans: [...plans.values()].filter((p) => p.exerciseId === ex.id), logs: mine, frozenWeeks: frozenWeeksFor(ex.id, mine, currentWeek), currentWeek });
        for (const c of out.create) {
          const id = planIdFor(ex.id, c.week, c.setNumber);
          plans.set(id, { ...c, id, programId: program.id, exerciseId: ex.id, createdAt: at, updatedAt: at });
        }
        for (const u of out.update) plans.set(u.id, { ...plans.get(u.id)!, ...u.goals, updatedAt: at });
      }
    };
    regenerate(1, made);
    const done = last ? shape.into : weeks;
    for (let w = 1; w <= done; w++) {
      days.forEach((day, d) => {
        const at = start + (w - 1) * WEEK + Math.floor((d * 6) / shape.days) * DAY + 18 * 3600_000;
        let t = at;
        for (const ex of exercises.filter((e) => e.dayId === day.id)) {
          for (const p of [...plans.values()].filter((x) => x.exerciseId === ex.id && x.week === w).sort((x, y) => x.setNumber - y.setNumber)) {
            t += 120_000;
            const top = ex.repRange === '6-8' ? 8 : 12;
            logs.push({ id: uuid(r), createdAt: t, updatedAt: t, programId: program.id, exerciseId: ex.id, setPlanId: p.id, week: w, date: t, actualWeight: p.goalWeight, actualReps: r() < 0.9 ? top : top - 1, done: true });
          }
          if (r() < 0.1) {
            const id = exerciseNoteIdFor(ex.id, w);
            training.push({ kind: 'exerciseNotes', data: { id, createdAt: t, updatedAt: t, programId: program.id, exerciseId: ex.id, week: w, text: 'felt good, a bit slow on the last set' } as BaseRecord });
          }
        }
        training.push({ kind: 'workouts', data: { id: uuid(r), createdAt: t, updatedAt: t, programId: program.id, dayId: day.id, week: w, startedAt: at, endedAt: t, activeMs: t - at } as BaseRecord });
        // Once a day rather than once a set: the same goals at the end of it.
        if (d === days.length - 1) regenerate(Math.min(w + 1, weeks), t);
      });
    }
    const ended = start + weeks * WEEK;
    structure.push({ kind: 'programStates', data: { id: program.id, programId: program.id, createdAt: made, updatedAt: last ? made : ended, ...(last ? { status: 'active' } : { status: 'ended', endedAt: ended }) } as unknown as BaseRecord });
    for (const p of plans.values()) training.push({ kind: 'setPlans', data: p });
    for (const l of logs) training.push({ kind: 'setLogs', data: l });
    start += weeks * WEEK;
  });
  // As they'd have reached the server: oldest change first.
  const byTime = (a: Row, b: Row) => a.data.updatedAt - b.data.updatedAt;
  return { structure, training: training.sort(byTime) };
}

/** The last two weeks' check-ins of one client. */
export function checkIns(now: number): CheckIn[] {
  const d = new Date(now);
  return [0, 7].map((back) => {
    const s = new Date(d.getFullYear(), d.getMonth(), d.getDate() - d.getDay() - back);
    const weekStart = `${s.getFullYear()}-${String(s.getMonth() + 1).padStart(2, '0')}-${String(s.getDate()).padStart(2, '0')}`;
    const at = s.getTime();
    return { id: checkInIdFor(weekStart), createdAt: at, updatedAt: at, weekStart, sleep: 4, soreness: 2, energy: 3, text: 'synthetic check-in' };
  });
}
