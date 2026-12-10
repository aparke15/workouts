/*
 * The body map: one week's sets per muscle group (see muscleWeek) as shades on a front and back
 * figure. It never counts sets itself, so it always agrees with the list under it. The shapes
 * are in src/ui/bodyPaths.ts.
 */
import { MUSCLES, type Muscle } from './library';
import { fmtNum } from './numbers';
import type { MuscleWeek } from './stats';

/** The muscle groups on the figure: all but cardio, which isn't a place on the body. */
export type Drawn = Exclude<Muscle, 'cardio'>;
export const DRAWN: readonly Drawn[] = MUSCLES.filter((m) => m !== 'cardio');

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
 * muscles of none of it, or all it knows is cardio.
 */
export function emptyReason(week: MuscleWeek): 'none' | 'unknown' | 'cardio' | undefined {
  if (week.muscles.length > 0) return undefined;
  if (week.sets === 0) return 'none';
  return week.unknown.sets > 0 ? 'unknown' : 'cardio';
}

/** The figure in words, for screen readers. `when` is "this week", "last week"... */
export function bodySummary(week: MuscleWeek, when: string): string {
  const [first, ...rest] = week.muscles.slice(0, 3).map((m) => `${m.muscle} ${fmtNum(m.sets)}`);
  if (!first) return `body map, ${when}: no muscle has sets`;
  const none = DRAWN.length - week.muscles.length;
  const others = none === 0 ? '' : `; ${none} ${none === 1 ? 'muscle has' : 'muscles have'} none`;
  return `body map, ${when}: most sets ${first}${rest.length ? `, then ${rest.join(', ')}` : ''}${others}`;
}
