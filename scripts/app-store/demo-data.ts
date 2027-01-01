/*
 * Made-up training for the App Store: a trainer, their clients and about three months of history.
 * The screenshots (ios/AppStore/capture.py) and the reviewer's demo accounts (fill-demo.ts) both
 * use it, so a reviewer sees what the screenshots show. Every person here is invented.
 *
 * Goals come from the app's own generatePlans, week by week as the sets are logged, so the data
 * is what the app itself would have written. The same `now` always gives the same records.
 */
import { BUILTIN_TEMPLATES, exerciseInput } from '../../src/db/templates';
import { generatePlans } from '../../src/domain/goals';
import { checkInIdFor, exerciseNoteIdFor, noteReplyIdFor, planIdFor } from '../../src/domain/ids';
import type { AccountKind, RecordKind } from '../../src/domain/kinds';
import { frozenWeeksFor } from '../../src/domain/progress';
import { parseRepRange } from '../../src/domain/repRange';
import type { BaseRecord, BodyEntry, CheckIn, Day, Exercise, Program, ProgramStatus, Rating, SetLog, SetPlan } from '../../src/domain/types';

export interface DemoRow<K extends string> {
  kind: K;
  data: BaseRecord;
}

export type PersonKey = 'trainer' | 'client' | 'riley' | 'jordan';

export interface DemoSpace {
  key: string;
  /** The client's name as their trainer sees it. A personal space has none. */
  name?: string;
  /** Whose personal space it is, or the client in it. A client who hasn't joined yet is missing. */
  person?: PersonKey;
  personal: boolean;
  rows: DemoRow<RecordKind>[];
}

export interface DemoPerson {
  type: 'trainer' | 'individual';
  rows: DemoRow<AccountKind>[];
  /** What this client shares with their trainer. */
  shares?: { weight: boolean; checkIns: boolean };
}

export interface Demo {
  people: Record<PersonKey, DemoPerson>;
  spaces: DemoSpace[];
}

const DAY = 86_400_000;
const MINUTE = 60_000;

/** Local midnight, `days` calendar days after the day of `t` (a clock change doesn't shift it). */
const dayAfter = (t: number, days: number): number => {
  const d = new Date(t);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate() + days).getTime();
};
const sundayOf = (t: number): number => dayAfter(t, -new Date(t).getDay());
const dateKey = (t: number): string => {
  const d = new Date(t);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const stamp = (at: number) => ({ createdAt: at, updatedAt: at });

/** Working weights in pounds for someone a year or so into lifting. */
const WEIGHTS: Record<string, number> = {
  'back squat': 185, 'romanian deadlift': 155, deadlift: 225, 'leg press': 270, 'leg curl': 80, 'calf raise': 135,
  'bench press': 145, 'barbell row': 125, 'overhead press': 85, 'lat pulldown': 120, 'skull crusher': 50, 'bicep curl': 50,
  'incline dumbbell press': 50, 'seated cable row': 120, 'dumbbell shoulder press': 40, 'chest fly': 30, 'lateral raise': 15,
  'face pull': 40, 'bulgarian split squat': 30, 'hip thrust': 185, 'leg extension': 90, 'seated calf raise': 70,
  'walking lunge': 30, 'tricep pushdown': 45, 'goblet squat': 40, 'dumbbell floor press': 40, 'bent-over dumbbell row': 40,
  'reverse lunge': 25, 'dumbbell row': 45, 'dumbbell hip thrust': 50, 'dumbbell back squat': 35, 'arnold press': 30,
  'single leg romanian deadlift': 30, 'rear delt fly': 15, 'hammer curl': 25,
};

interface Block {
  /** Prefix of every id, so a second run writes the same records. */
  id: string;
  template: string;
  name: string;
  weeks: number;
  status: ProgramStatus;
  /** The Sunday its first week starts. */
  start: number;
  /** Weekdays (Sunday = 0) each of its days is trained on. */
  weekdays: number[];
  /** Nothing is trained from this time on. */
  until: number;
  /** Share of WEIGHTS it starts at. */
  load?: number;
  tags?: string[];
  notes?: string;
}

const hour = [17, 18, 7, 12];

/** One program with its days, exercises, goals, logged sets and finished workouts. */
function block(b: Block): { rows: DemoRow<RecordKind>[]; exercises: Exercise[]; trained: Set<string> } {
  const template = BUILTIN_TEMPLATES.find((t) => t.id === b.template);
  if (!template) throw new Error(`no built-in template called ${b.template}`);
  const made = b.start - 2 * DAY;
  const rows: DemoRow<RecordKind>[] = [];
  const program: Program = {
    id: b.id, ...stamp(made), name: b.name, type: 'strength', weeks: b.weeks, notes: b.notes ?? '', isTemplate: false,
    ...(b.tags ? { tags: b.tags } : {}),
  };
  const days: Day[] = [];
  const exercises: Exercise[] = [];
  template.days.forEach((d, i) => {
    const day: Day = { id: `${b.id}-d${i + 1}`, ...stamp(made), programId: b.id, name: d.name, order: i, type: d.type };
    days.push(day);
    let superset: string | undefined;
    (d.exercises ?? []).forEach((x, order) => {
      const id = `${day.id}-x${order + 1}`;
      const linked = superset;
      superset = x.supersetWithNext ? (superset ?? `${id}-ss`) : undefined;
      const weight = x.metric === 'weight_reps' ? WEIGHTS[x.name] : undefined;
      if (x.metric === 'weight_reps' && weight === undefined) throw new Error(`no made-up weight for ${x.name}`);
      exercises.push({
        ...exerciseInput(x, 'lb'), id, ...stamp(made), programId: b.id, dayId: day.id, order, weekSetCounts: {}, activeFromWeek: 1,
        ...(weight === undefined ? {} : { startWeight: Math.max(5, Math.round((weight * (b.load ?? 1)) / 5) * 5) }),
        ...(linked ?? superset ? { supersetId: linked ?? superset } : {}),
      });
    });
  });

  const plans = new Map<string, SetPlan>();
  const logs: SetLog[] = [];
  const trained = new Set<string>();
  const regenerate = (week: number, at: number) => {
    for (const exercise of exercises) {
      const mine = logs.filter((l) => l.exerciseId === exercise.id);
      const result = generatePlans({
        exercise, programWeeks: b.weeks, plans: [...plans.values()].filter((p) => p.exerciseId === exercise.id), logs: mine,
        frozenWeeks: frozenWeeksFor(exercise.id, mine, week), currentWeek: week,
      });
      for (const p of result.create) {
        const id = planIdFor(exercise.id, p.week, p.setNumber);
        plans.set(id, clean({ id, ...stamp(at), programId: b.id, exerciseId: exercise.id, ...p }));
      }
      for (const u of result.update) plans.set(u.id, clean({ ...plans.get(u.id)!, ...u.goals, updatedAt: at }));
      for (const id of result.remove) plans.delete(id);
    }
  };

  regenerate(1, made);
  for (let week = 1; week <= b.weeks; week++) {
    let last = 0;
    days.forEach((day, d) => {
      const weekday = b.weekdays[d];
      if (weekday === undefined) return;
      const date = new Date(dayAfter(b.start, (week - 1) * 7 + weekday));
      const startedAt = new Date(date.getFullYear(), date.getMonth(), date.getDate(), hour[d % hour.length], 5 + ((week * 7 + d * 11) % 40)).getTime();
      let at = startedAt + 4 * MINUTE;
      const mine = exercises.filter((x) => x.dayId === day.id);
      const planned = mine.flatMap((x) => [...plans.values()].filter((p) => p.exerciseId === x.id && p.week === week).sort((p, q) => p.setNumber - q.setNumber));
      const endedAt = startedAt + (planned.length * 3 + 9) * MINUTE;
      if (endedAt >= b.until) return;
      for (const plan of planned) {
        const exercise = mine.find((x) => x.id === plan.exerciseId)!;
        logs.push(log(exercise, plan, at, week));
        at += 3 * MINUTE;
      }
      trained.add(`${day.id}:${week}`);
      last = endedAt;
      rows.push({
        kind: 'workouts',
        data: { id: `${day.id}-w${week}`, ...stamp(endedAt), programId: b.id, dayId: day.id, week, startedAt, endedAt, activeMs: endedAt - startedAt } as BaseRecord,
      });
    });
    if (last === 0) break;
    const done = days.every((day, d) => b.weekdays[d] === undefined || trained.has(`${day.id}:${week}`));
    regenerate(done ? Math.min(week + 1, b.weeks) : week, last);
  }

  const ended = b.status === 'ended' ? (logs.at(-1)?.date ?? made) + 10 * MINUTE : undefined;
  const state = { id: b.id, createdAt: made, updatedAt: ended ?? made, programId: b.id, status: b.status, ...(ended ? { endedAt: ended } : {}) };
  return {
    exercises,
    trained,
    rows: [
      { kind: 'programs', data: program },
      ...days.map((data) => ({ kind: 'days' as const, data })),
      ...exercises.map((data) => ({ kind: 'exercises' as const, data })),
      ...[...plans.values()].map((data) => ({ kind: 'setPlans' as const, data })),
      ...logs.map((data) => ({ kind: 'setLogs' as const, data })),
      ...rows,
      { kind: 'programStates', data: state },
    ],
  };
}

const clean = <T extends object>(row: T): T => Object.fromEntries(Object.entries(row).filter(([, v]) => v !== undefined)) as T;

/** Every other week a lift tops its range and earns more weight. In between, the later sets fall a rep or two short. */
function log(x: Exercise, plan: SetPlan, date: number, week: number): SetLog {
  const range = parseRepRange(x.repRange);
  const top = (week + x.order) % 2 === 0;
  const short = top ? 0 : Math.max(0, plan.setNumber - 1);
  const reps = Math.max(range?.min ?? 1, (plan.goalReps ?? range?.max ?? 10) - short);
  return clean({
    id: `${plan.id}:log`, ...stamp(date), programId: x.programId, exerciseId: x.id, setPlanId: plan.id, week, date, done: true,
    actualWeight: x.metric === 'weight_reps' ? plan.goalWeight : undefined,
    actualReps: x.metric === 'time' ? undefined : reps,
    actualTime: x.metric === 'time' ? Math.max(range?.min ?? 20, (plan.goalTime ?? 60) - short * 5) : undefined,
  });
}

function weighIns(now: number): BodyEntry[] {
  const out: BodyEntry[] = [];
  for (let back = 80; back >= 0; back -= 2) {
    const at = dayAfter(now, -back) + 7 * 60 * MINUTE;
    if (at > now) continue;
    const date = dateKey(at);
    const weight = 181.4 + back * 0.055 + [0.4, -0.6, 0.1, 0.7, -0.3][(back / 2) % 5]!;
    out.push(clean({ id: `w-${date}`, ...stamp(at), date, unit: 'lb' as const, weight: Math.round(weight * 10) / 10, bodyFat: back % 14 === 0 ? Math.round((17.8 + back * 0.02) * 10) / 10 : undefined }));
  }
  return out;
}

function checkIns(now: number, weeks: [Rating, Rating, Rating, string?][]): CheckIn[] {
  return weeks.map(([sleep, soreness, energy, text], back) => {
    const sunday = dayAfter(sundayOf(now), -7 * back);
    const weekStart = dateKey(sunday);
    return clean({ id: checkInIdFor(weekStart), ...stamp(Math.min(now - 60 * MINUTE, sunday + 2 * DAY)), weekStart, sleep, soreness, energy, text });
  });
}

/** The last week, day and time an exercise was trained in a block, to hang a note on. */
function lastTrained(b: ReturnType<typeof block>, name: string): { exercise: Exercise; week: number; at: number } | undefined {
  let found: { exercise: Exercise; week: number; at: number } | undefined;
  for (const exercise of b.exercises.filter((x) => x.name === name)) {
    for (const row of b.rows) {
      const l = row.data as SetLog;
      if (row.kind === 'setLogs' && l.exerciseId === exercise.id && (!found || l.date > found.at)) found = { exercise, week: l.week, at: l.date };
    }
  }
  return found;
}

function note(b: ReturnType<typeof block>, name: string, text: string, reply?: string): DemoRow<RecordKind>[] {
  const last = lastTrained(b, name);
  if (!last) return [];
  const base = { programId: last.exercise.programId, exerciseId: last.exercise.id, week: last.week };
  const at = last.at + 5 * MINUTE;
  return [
    { kind: 'exerciseNotes', data: { id: exerciseNoteIdFor(base.exerciseId, base.week), ...stamp(at), ...base, text } as BaseRecord },
    ...(reply ? [{ kind: 'noteReplies' as const, data: { id: noteReplyIdFor(base.exerciseId, base.week), ...stamp(at + 90 * MINUTE), ...base, text: reply } as BaseRecord }] : []),
  ];
}

export function buildDemo(now: number): Demo {
  const week = sundayOf(now);
  const upperLower = { template: 'upper-lower-4', weekdays: [1, 2, 4, 5] };
  const fullBody = { template: 'full-body-3', weekdays: [1, 3, 5] };
  const home = { template: 'dumbbell-full-body-3', weekdays: [1, 3, 6] };

  const samBefore = block({ ...fullBody, id: 'demo-sam-base', name: 'full body base', weeks: 7, status: 'ended', start: dayAfter(week, -77), until: dayAfter(week, -28), load: 0.85 });
  const sam = block({ ...upperLower, id: 'demo-sam-strength', name: 'strength block', weeks: 8, status: 'active', start: dayAfter(week, -28), until: now, notes: 'leave a rep or two in the tank on the big lifts.' });
  // Riley stopped a week and a half ago, so the trainer has someone to follow up with.
  const riley = block({ ...home, id: 'demo-riley-home', name: 'dumbbells at home', weeks: 8, status: 'active', start: dayAfter(week, -35), until: dayAfter(week, -8), load: 0.7 });
  const jordan = block({ ...fullBody, id: 'demo-jordan-full', name: 'full body, 3 days', weeks: 8, status: 'active', start: dayAfter(week, -21), until: now, load: 0.75 });
  const own = block({ ...upperLower, id: 'demo-own-upper-lower', name: 'upper/lower', weeks: 8, status: 'active', start: dayAfter(week, -21), until: now, load: 1.1, tags: ['strength'] });
  const library = block({ ...fullBody, id: 'demo-own-starter', name: 'starter: full body', weeks: 6, status: 'inactive', start: dayAfter(week, -42), until: 0, load: 0.5, tags: ['beginner'] });

  const settings = { kind: 'accountSettings' as const, data: { id: 'settings', ...stamp(week - 70 * DAY), unit: 'lb' } as BaseRecord };
  const account = <K extends AccountKind>(kind: K, list: BaseRecord[]): DemoRow<AccountKind>[] => list.map((data) => ({ kind, data }));
  return {
    people: {
      trainer: { type: 'trainer', rows: [settings] },
      client: {
        type: 'individual',
        rows: [
          settings,
          ...account('bodyEntries', weighIns(now)),
          ...account('checkIns', checkIns(now, [[4, 2, 4, 'Slept well. Squats felt strong.'], [3, 3, 4], [4, 2, 5], [3, 4, 3, 'Sore after the first week.']])),
          { kind: 'timers', data: { id: 'demo-finisher', ...stamp(week - 20 * DAY), name: 'bike finisher', timer: { repeat: 1, restBetween: 0, blocks: [{ kind: 'tabata', work: 20, rest: 10, rounds: 8, label: 'bike' }] } } as BaseRecord },
        ],
        shares: { weight: true, checkIns: true },
      },
      riley: { type: 'individual', rows: [settings] },
      jordan: { type: 'individual', rows: [settings, ...account('checkIns', checkIns(now, [[3, 3, 3, 'Busy week, but I got my sessions in.']]))], shares: { weight: false, checkIns: true } },
    },
    spaces: [
      { key: 'own', person: 'trainer', personal: true, rows: [...own.rows, ...library.rows] },
      {
        key: 'sam', name: 'Sam', person: 'client', personal: false,
        rows: [
          ...samBefore.rows, ...sam.rows,
          ...note(sam, 'back squat', 'Last set was slow but my depth was good.', 'Great work. Keep the same weight next week.'),
          ...note(sam, 'barbell row', 'Grip gave out before my back did.'),
        ],
      },
      { key: 'riley', name: 'Riley', person: 'riley', personal: false, rows: riley.rows },
      { key: 'jordan', name: 'Jordan', person: 'jordan', personal: false, rows: [...jordan.rows, ...note(jordan, 'back squat', 'Should I be going deeper on these?')] },
      { key: 'casey', name: 'Casey', personal: false, rows: [] },
    ],
  };
}
