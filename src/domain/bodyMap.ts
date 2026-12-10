/*
 * The body map: one week's sets per muscle group (see muscleWeek) as shades on a front and back
 * figure. It never counts sets itself, so it always agrees with the list under it. The shapes
 * are in src/ui/bodyPaths.ts.
 */
import { groupsOf, MUSCLES, type MuscleGroup } from './library';
import { fmtNum } from './numbers';
import type { MuscleWeek } from './stats';

/** The muscle groups on the figure: every one sets count for. */
export type Drawn = MuscleGroup;
export const DRAWN: readonly Drawn[] = [...new Set(MUSCLES.flatMap(groupsOf))];

/** How strongly a muscle is shaded. Fixed set counts, so one week can be compared with another. */
export type Band = 0 | 1 | 2 | 3;
/** The sets bands 2 and 3 start at. Band 1 is anything above none. */
export const BAND_STARTS = [4, 10] as const;
/** The accent's opacity over the body color, by band. */
export const BAND_OPACITY = [0, 0.35, 0.65, 1] as const;
/** Sets move in halves, so the labels do too. */
export const BAND_LABELS = ['0', '½–3½', '4–9½', '10+'] as const;

export function setBand(sets: number): Band {
  if (sets <= 0) return 0;
  return sets < BAND_STARTS[0] ? 1 : sets < BAND_STARTS[1] ? 2 : 3;
}

export interface Heat {
  muscle: Drawn;
  sets: number;
  band: Band;
  exercises: readonly string[];
}

/** Every drawn muscle's sets for the week, those with none included, in DRAWN order. */
export function heatOf(week: MuscleWeek): Heat[] {
  const of = new Map(week.muscles.map((m) => [m.muscle, m]));
  return DRAWN.map((muscle) => {
    const m = of.get(muscle);
    return { muscle, sets: m?.sets ?? 0, band: setBand(m?.sets ?? 0), exercises: m?.exercises ?? [] };
  });
}

/**
 * Why no muscle has sets, or undefined when one does: nothing was logged, the library knows the
 * muscles of none of it, or all it knows is cardio, stretches, or both.
 */
export function emptyReason(week: MuscleWeek): 'none' | 'unknown' | 'cardio' | 'stretches' | 'cardio_stretches' | undefined {
  if (week.muscles.length > 0) return undefined;
  if (week.sets === 0) return 'none';
  if (week.unknown.sets > 0) return 'unknown';
  if (week.stretches === 0) return 'cardio';
  return week.stretches === week.sets ? 'stretches' : 'cardio_stretches';
}

const DAY = 86400_000;

/** Calendar days from `then` to `now`, in local time (0 = the same day), immune to clock changes. */
function calendarDays(then: number, now: number): number {
  const a = new Date(then);
  const b = new Date(now);
  return Math.round((Date.UTC(b.getFullYear(), b.getMonth(), b.getDate()) - Date.UTC(a.getFullYear(), a.getMonth(), a.getDate())) / DAY);
}

/** When a muscle was last trained: "today", "yesterday", "3 days ago", or "not yet" if never. */
export function lastTrainedText(at: number | undefined, now: number): string {
  if (at === undefined) return 'not yet';
  const days = Math.max(0, calendarDays(at, now));
  return days === 0 ? 'today' : days === 1 ? 'yesterday' : `${days} days ago`;
}

/** "1 set", "4.5 sets". */
export const setsText = (n: number): string => `${fmtNum(n)} ${n === 1 ? 'set' : 'sets'}`;

/**
 * The line above the figures. With nothing picked, the week's top muscle (two when tied, and how many more), or why there is none;
 * with a muscle picked, its sets, when it was last trained (on this week), and the exercises that gave them. `when` is "this week"...
 */
export function readout(week: MuscleWeek, picked: Drawn | null, when: string, lastTrained?: string): string {
  if (picked) {
    const h = heatOf(week).find((x) => x.muscle === picked)!;
    return [picked, setsText(h.sets), ...(lastTrained ? [lastTrained] : []), ...(h.exercises.length ? [h.exercises.join(', ')] : [])].join(' · ');
  }
  const top = week.muscles[0];
  if (top) {
    const tied = week.muscles.filter((m) => m.sets === top.sets).map((m) => m.muscle);
    return `most: ${tied.slice(0, 2).join(', ')}${tied.length > 2 ? ` +${tied.length - 2}` : ''} · ${setsText(top.sets)}`;
  }
  return {
    none: `no sets ${when} yet`,
    unknown: "the library doesn't know these exercises yet",
    cardio: `only cardio ${when}, which isn't on the body map`,
    stretches: `only stretches ${when}, which don't count on the body map`,
    cardio_stretches: `only cardio and stretches ${when}, which don't count on the body map`,
  }[emptyReason(week) ?? 'none'];
}

/** The figure in words, for screen readers. `when` is "this week", "last week"... */
export function bodySummary(week: MuscleWeek, when: string): string {
  const [first, ...rest] = week.muscles.slice(0, 3).map((m) => `${m.muscle} ${fmtNum(m.sets)}`);
  if (!first) return `body map, ${when}: no muscle has sets`;
  const none = DRAWN.length - week.muscles.length;
  const others = none === 0 ? '' : `; ${none} ${none === 1 ? 'muscle has' : 'muscles have'} none`;
  return `body map, ${when}: most sets ${first}${rest.length ? `, then ${rest.join(', ')}` : ''}${others}`;
}
