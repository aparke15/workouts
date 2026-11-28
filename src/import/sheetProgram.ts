import { parseRepRange } from '../domain/repRange';
import type { Day, DayType, Exercise, ID, Metric, Program, SetLog, SetPlan } from '../domain/types';
import { EXPORT_FORMAT, EXPORT_VERSION, type ProgramExport } from '../db/io';
import type { Cell, Sheet } from './xlsx';

/*
 * Converts the "one tab per day" training spreadsheet into a program with logs.
 *
 * Strength tabs:            | goal       | week 1                        | week 2 ...
 *                           |            | set | weight goal | actual | reps/time
 *   Exercise | sets | range | set rows...
 * A weight cell of "x" means "no weight" (timed or bodyweight).
 *
 * Circuit tabs: exercise names in one column, then per week a "move" and "rest" time,
 * with a "repeat xN" row giving the number of rounds.
 *
 * Anything else becomes a day whose notes hold the tab's text.
 */

export interface ConvertOptions {
  name: string;
  now: number;
  newId: () => ID;
}

const DAY_MS = 86_400_000;

const str = (c: Cell | undefined): string => (c === null || c === undefined ? '' : String(c).trim());
const lower = (c: Cell | undefined) => str(c).toLowerCase();
const isX = (c: Cell | undefined) => lower(c) === 'x';

/** 65 → 65, "10 ea" → 10, "30s" → 30, "1m" → 60, "x"/"" → undefined. */
export function num(c: Cell | undefined): number | undefined {
  if (typeof c === 'number') return Number.isFinite(c) ? c : undefined;
  const s = str(c);
  if (!s || isX(s)) return undefined;
  const r = parseRepRange(s);
  if (r && !s.includes('-')) return r.min;
  const f = parseFloat(s);
  return Number.isFinite(f) ? f : undefined;
}

export function dayFromSheetName(name: string): { name: string; type: DayType } {
  const clean = name.replace(/\(.*?\)/g, '').replace(/\s+/g, ' ').trim().toLowerCase();
  return { name: clean || name.toLowerCase(), type: /cardio/i.test(name) ? 'cardio' : 'strength' };
}

interface WeekCol {
  week: number;
  col: number;
}

function findWeekHeader(rows: Cell[][]): { row: number; weeks: WeekCol[] } | null {
  for (const [r, row] of rows.entries()) {
    const weeks: WeekCol[] = [];
    row.forEach((c, col) => {
      const m = /^week\s*(\d+)$/i.exec(str(c));
      if (m?.[1]) weeks.push({ week: Number(m[1]), col });
    });
    if (weeks.length) return { row: r, weeks };
  }
  return null;
}

interface Parsed {
  exercises: {
    ex: Omit<Exercise, 'id' | 'programId' | 'dayId' | 'createdAt' | 'updatedAt'>;
    plans: { week: number; setNumber: number; goalWeight?: number; goalReps?: number; goalTime?: number; actual?: { weight?: number; reps?: number; time?: number } }[];
  }[];
  notes?: string;
  maxWeek: number;
}

function parseStrength(rows: Cell[][], header: { row: number; weeks: WeekCol[] }): Parsed | null {
  // Sub-header row: "set | goal | actual | reps/time" under each week.
  const first = header.weeks[0];
  if (!first) return null;
  const subRow = rows.findIndex((row, r) => r > header.row && lower(row[first.col]) === 'set');
  if (subRow < 0) return null;
  const offsets = (col: number) => {
    const sub = rows[subRow] ?? [];
    const find = (pred: (s: string) => boolean) => {
      for (let i = 1; i <= 4; i++) if (pred(lower(sub[col + i]))) return col + i;
      return undefined;
    };
    return { goal: find((s) => s === 'goal'), actual: find((s) => s === 'actual'), reps: find((s) => s.startsWith('rep') || s.startsWith('time')) };
  };

  const out: Parsed = { exercises: [], maxWeek: Math.max(...header.weeks.map((w) => w.week)) };
  for (let r = subRow + 1; r < rows.length; r++) {
    const row = rows[r] ?? [];
    const name = str(row[0]);
    if (!name) continue;
    const declared = num(row[1]);
    const range = str(row[2]) || '8-12';
    // Block = this row plus following rows until the next name (capped at the declared set count).
    let end = r + 1;
    while (end < rows.length && !str(rows[end]?.[0]) && rows[end]?.some((c) => c !== null)) end++;
    const count = declared && declared > 0 ? Math.min(declared, end - r) : end - r;
    const block = rows.slice(r, r + count);

    const cols = header.weeks.map((w) => ({ ...w, ...offsets(w.col) }));
    const hasWeight = block.some((b) => cols.some((c) => (c.goal !== undefined && num(b[c.goal]) !== undefined && num(b[c.goal])! > 0) || (c.actual !== undefined && num(b[c.actual]) !== undefined)));
    const parsedRange = parseRepRange(range);
    const metric: Metric = hasWeight ? 'weight_reps' : parsedRange?.kind === 'seconds' ? 'time' : 'reps_only';
    const top = parsedRange?.max;

    const plans: Parsed['exercises'][number]['plans'] = [];
    for (const c of cols) {
      block.forEach((b, i) => {
        const goalW = c.goal !== undefined ? num(b[c.goal]) : undefined;
        const actualW = c.actual !== undefined ? num(b[c.actual]) : undefined;
        const value = c.reps !== undefined ? num(b[c.reps]) : undefined;
        const plan: Parsed['exercises'][number]['plans'][number] = { week: c.week, setNumber: i + 1 };
        if (metric === 'weight_reps') {
          plan.goalWeight = goalW && goalW > 0 ? goalW : actualW;
          plan.goalReps = top;
          if (value !== undefined) plan.actual = { weight: actualW ?? plan.goalWeight, reps: value };
        } else if (metric === 'reps_only') {
          plan.goalReps = top;
          if (value !== undefined) plan.actual = { reps: value };
        } else {
          plan.goalTime = top;
          if (value !== undefined) plan.actual = { time: value };
        }
        plans.push(plan);
      });
    }
    const firstWeight = plans.find((p) => p.week === first.week && p.setNumber === 1)?.goalWeight;
    out.exercises.push({
      ex: {
        name: name.toLowerCase(),
        order: out.exercises.length,
        metric,
        repRange: range,
        defaultSets: count,
        startWeight: metric === 'weight_reps' ? firstWeight : undefined,
        progression: metric === 'weight_reps' ? { type: 'double_progression', increment: 5, unit: 'lb' } : { type: 'none', increment: 0, unit: 'lb' },
        restSeconds: metric === 'weight_reps' ? 90 : 60,
        weekSetCounts: {},
        activeFromWeek: 1,
      },
      plans,
    });
    r += count - 1;
  }
  return out.exercises.length ? out : null;
}

function parseCircuit(rows: Cell[][], header: { row: number; weeks: WeekCol[] }): Parsed | null {
  const sub = rows[header.row + 1] ?? [];
  const first = header.weeks[0];
  if (!first || lower(sub[first.col]) !== 'move') return null;
  const nameCol = first.col - 1;
  const repeatRow = rows.find((row) => header.weeks.some((w) => /repeat/i.test(str(row[w.col]))));
  const rounds = (w: WeekCol) => Number(/(\d+)/.exec(str(repeatRow?.[w.col]))?.[1] ?? 1);

  const out: Parsed = { exercises: [], maxWeek: Math.max(...header.weeks.map((w) => w.week)) };
  for (let r = header.row + 2; r < rows.length; r++) {
    const row = rows[r] ?? [];
    const name = str(row[nameCol]);
    if (!name || header.weeks.some((w) => /repeat/i.test(str(row[w.col])))) continue;
    const plans: Parsed['exercises'][number]['plans'] = [];
    let rest = 0;
    let lastMove: number | undefined;
    for (const w of header.weeks) {
      const move = num(row[w.col]);
      if (move === undefined) continue;
      lastMove = move;
      rest = num(row[w.col + 1]) ?? rest;
      for (let s = 1; s <= rounds(w); s++) plans.push({ week: w.week, setNumber: s, goalTime: move });
    }
    if (!plans.length || lastMove === undefined) continue;
    out.exercises.push({
      ex: {
        name: name.toLowerCase(),
        order: out.exercises.length,
        metric: 'time',
        repRange: `${lastMove}s`,
        defaultSets: Math.max(...header.weeks.map(rounds)),
        progression: { type: 'none', increment: 0, unit: 'lb' },
        restSeconds: rest,
        weekSetCounts: {},
        activeFromWeek: Math.min(...plans.map((p) => p.week)),
      },
      plans,
    });
  }
  return out.exercises.length ? out : null;
}

function parseSheet(sheet: Sheet): Parsed {
  const header = findWeekHeader(sheet.rows);
  const parsed = header ? (parseCircuit(sheet.rows, header) ?? parseStrength(sheet.rows, header)) : null;
  if (parsed) return parsed;
  const notes = sheet.rows
    .flat()
    .map(str)
    .filter(Boolean)
    .join(' · ')
    .toLowerCase();
  return { exercises: [], notes, maxWeek: 0 };
}

export function sheetsToProgram(sheets: Sheet[], opts: ConvertOptions): ProgramExport {
  const { now, newId } = opts;
  const parsed = sheets.map((s) => ({ sheet: s, p: parseSheet(s) }));
  const weeks = Math.max(1, ...parsed.map(({ p }) => p.maxWeek));
  const base = { createdAt: now, updatedAt: now };
  const program: Program = { ...base, id: newId(), name: opts.name, weeks, notes: 'imported from spreadsheet', isTemplate: false };
  const days: Day[] = [];
  const exercises: Exercise[] = [];
  const setPlans: SetPlan[] = [];
  const setLogs: SetLog[] = [];

  parsed.forEach(({ sheet, p }, order) => {
    const d = dayFromSheetName(sheet.name);
    const day: Day = { ...base, id: newId(), programId: program.id, name: d.name, type: d.type, order, notes: p.notes };
    days.push(day);
    for (const { ex, plans } of p.exercises) {
      const exercise: Exercise = { ...base, ...ex, id: newId(), programId: program.id, dayId: day.id };
      exercises.push(exercise);
      for (const pl of plans) {
        const plan: SetPlan = {
          ...base,
          id: newId(),
          programId: program.id,
          exerciseId: exercise.id,
          week: pl.week,
          setNumber: pl.setNumber,
          goalWeight: pl.goalWeight,
          goalReps: pl.goalReps,
          goalTime: pl.goalTime,
        };
        setPlans.push(plan);
        // The sheet has no dates: approximate one per week/day so "most recent" ordering works.
        const date = now - (weeks - pl.week) * 7 * DAY_MS - (parsed.length - order) * DAY_MS;
        // A set with no actual value (empty cell, or a circuit never logged) was skipped.
        setLogs.push({
          ...base,
          id: newId(),
          programId: program.id,
          exerciseId: exercise.id,
          setPlanId: plan.id,
          week: pl.week,
          date,
          actualWeight: pl.actual?.weight,
          actualReps: pl.actual?.reps,
          actualTime: pl.actual?.time,
          done: pl.actual !== undefined,
        });
      }
    }
  });

  return { format: EXPORT_FORMAT, version: EXPORT_VERSION, exportedAt: new Date(now).toISOString(), program, days, exercises, setPlans, setLogs };
}
