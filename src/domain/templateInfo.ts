import { timerSeconds, type IntervalTimer } from './intervals';
import { historyKey, type Equipment } from './library';
import { perSideOf, type PerSide } from './perSide';
import { PROGRAM_TYPES } from './programState';
import { parseRepRange } from './repRange';
import type { Metric, ProgramType, Progression } from './types';

/*
 * What the template pickers say about the built-in templates (programs and one-off workouts) and
 * how they filter them. Pure: the templates themselves are in db/templates.ts and
 * db/workoutTemplates.ts.
 */

/** A built-in template's suggested experience. Not stored on what's made from it. */
export const LEVELS = ['beginner', 'intermediate', 'advanced'] as const;
export type Level = (typeof LEVELS)[number];

/** The parts of a template's exercise this reads. */
export interface TemplateMove {
  name: string;
  metric: Metric;
  repRange: string;
  defaultSets: number;
  restSeconds: number;
  progression: Progression;
  timer?: IntervalTimer;
  perSide?: PerSide;
  notes?: string;
  supersetWithNext?: boolean;
}

/** What a template needs: the library's words, but the things the library only calls "other" by name. */
export type TemplateEquipment = Exclude<Equipment, 'other'> | 'plyo box' | 'medicine ball';

interface WithEquipment {
  equipment: TemplateEquipment[];
}

interface WithDays {
  days: { name: string; exercises?: TemplateMove[] }[];
}

// ---------- how long ----------

/** A set of reps, roughly. */
const SET_SECONDS = 40;
/** Walking over, loading the bar, adjusting the seat. */
const SETUP_SECONDS = 60;

function workSeconds(x: TemplateMove): number {
  if (x.metric === 'interval') return x.timer ? timerSeconds(x.timer) : 0;
  const once = x.metric === 'time' ? (parseRepRange(x.repRange)?.max ?? 0) : SET_SECONDS;
  return once * (perSideOf(x).amount ? 2 : 1);
}

/** Exercises in the order they're done, a superset as one group. */
export function groupMoves<T extends TemplateMove>(exercises: T[]): T[][] {
  const groups: T[][] = [];
  exercises.forEach((x, i) => {
    if (exercises[i - 1]?.supersetWithNext) groups[groups.length - 1]!.push(x);
    else groups.push([x]);
  });
  return groups;
}

/** About how long a day takes, to the nearest 5 minutes: work, rests (one per round of a superset) and setting up, not warming up. */
export function estimateMinutes(exercises: TemplateMove[]): number {
  let seconds = 0;
  let lastRest = 0;
  for (const group of groupMoves(exercises)) {
    lastRest = Math.max(...group.map((x) => x.restSeconds));
    seconds += Math.max(...group.map((x) => x.defaultSets)) * lastRest;
    for (const x of group) seconds += x.defaultSets * workSeconds(x) + (x.metric === 'weight_reps' ? SETUP_SECONDS : 0);
  }
  return Math.max(5, Math.round((seconds - lastRest) / 300) * 5);
}

/** "~45 min", or "~30-50 min" when a program's days differ by more than 15 minutes. */
export function minutesText(days: (TemplateMove[] | undefined)[]): string {
  const each = days.map((d) => estimateMinutes(d ?? []));
  const [min, max] = [Math.min(...each), Math.max(...each)];
  if (max - min > 15) return `~${min}-${max} min`;
  return `~${Math.round(each.reduce((a, b) => a + b, 0) / each.length / 5) * 5} min`;
}

// ---------- filters ----------

/** A template's days are one week. */
export const daysPerWeek = (tpl: WithDays): number => tpl.days.length;

/** What someone has to train with. None picked: a gym, so everything fits. */
export const EQUIPMENT_FILTERS = ['dumbbells', 'no equipment'] as const;
export type EquipmentFilter = (typeof EQUIPMENT_FILTERS)[number];

const HAS: Record<EquipmentFilter, TemplateEquipment[]> = { dumbbells: ['dumbbell', 'bodyweight'], 'no equipment': ['bodyweight'] };

/** Whether everything the template needs is there. */
export const fitsEquipment = (tpl: WithEquipment, filter: EquipmentFilter): boolean => tpl.equipment.every((q) => HAS[filter].includes(q));

export interface ProgramFilters {
  days?: number;
  level?: Level;
  equipment?: EquipmentFilter;
}

export const matches = (tpl: WithDays & WithEquipment & { level: Level }, f: ProgramFilters): boolean =>
  (f.days === undefined || daysPerWeek(tpl) === f.days) && (f.level === undefined || tpl.level === f.level) && (f.equipment === undefined || fitsEquipment(tpl, f.equipment));

export const SHORT_MINUTES = 30;

export interface WorkoutFilters {
  /** Only ones of about half an hour or less. */
  short?: boolean;
  equipment?: EquipmentFilter;
}

export const matchesWorkout = (tpl: WithEquipment & { exercises: TemplateMove[] }, f: WorkoutFilters): boolean =>
  (!f.short || estimateMinutes(tpl.exercises) <= SHORT_MINUTES) && (f.equipment === undefined || fitsEquipment(tpl, f.equipment));

/** Grouped strength, cardio, mobility; a type with none is left out. */
export const byType = <T extends { programType?: ProgramType }>(list: T[]): [ProgramType, T[]][] =>
  PROGRAM_TYPES.map((t): [ProgramType, T[]] => [t, list.filter((x) => (x.programType ?? 'strength') === t)]).filter(([, l]) => l.length > 0);

// ---------- start weights ----------

/** A weighted lift of a template, once however many days have it (they share a history). */
export interface TemplateLift {
  key: string;
  name: string;
  days: string[];
  /** From the first day that has it. */
  repRange: string;
  progression: Progression;
  perSide: PerSide;
}

/** The template's weighted lifts in the order they first come up. */
export function liftsOf(tpl: WithDays): TemplateLift[] {
  const lifts = new Map<string, TemplateLift>();
  for (const d of tpl.days) {
    for (const x of d.exercises ?? []) {
      if (x.metric !== 'weight_reps') continue;
      const key = historyKey(x.name, x.metric);
      const seen = lifts.get(key);
      if (!seen) lifts.set(key, { key, name: x.name, days: [d.name], repRange: x.repRange, progression: x.progression, perSide: perSideOf(x) });
      else if (!seen.days.includes(d.name)) seen.days.push(d.name);
    }
  }
  return [...lifts.values()];
}
