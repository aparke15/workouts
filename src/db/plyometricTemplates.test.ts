import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { perSideOf } from '../domain/perSide';
import { parseRepRange } from '../domain/repRange';
import type { Level } from '../domain/templateInfo';
import { BUILTIN_TEMPLATES, type TemplateExercise } from './templates';
import { WORKOUT_TEMPLATES } from './workoutTemplates';

/*
 * The jumping and throwing templates against docs/plyometrics/README.md ("programming"): foot
 * contacts a session, reps a set, rests and order. Intensity comes from the reviewed list there.
 */

const PLYOMETRIC = ['first-jumps-2', 'jump-up-and-out-2', 'jump-and-lift-3', 'jump-basics', 'box-jumps', 'side-to-side', 'throw-and-push', 'light-hops'];

const csv = readFileSync(new URL('../../docs/plyometrics/plyometrics.csv', import.meta.url), 'utf8').trim().split('\n').slice(1);
// The first six columns are never quoted.
const intensity = new Map(csv.map((line) => line.split(',')).map((c) => [c[0]!, c[5]!]));
// Already in the catalog, so not in the list.
intensity.set('box jump', 'medium').set('medicine ball slam', 'medium');

// Everything else in these templates. A jump the list lacks, like a tuck jump, would go uncounted.
const LIFTS = ['back squat', 'romanian deadlift', 'bench press', 'barbell row', 'overhead press', 'pull-up', 'deadlift', 'bulgarian split squat'];

const isPlyometric = (x: TemplateExercise) => intensity.has(x.name);
const isUpper = (x: TemplateExercise) => /medicine ball|push-up/.test(x.name);
const isDepth = (x: TemplateExercise) => /^depth (jump|drop)/.test(x.name);
const isLowLevel = (x: TemplateExercise) => /^(pogo jump|power skip|(lateral|front-to-back) line hop|alternating box push-off)/.test(x.name);
/** Lands on one foot, skips aside: those are low-level. */
const oneFoot = (x: TemplateExercise) => /single-leg|\bbound/.test(x.name);

/** Every time a foot, or both together, lands: a depth jump lands twice, and a set each side is two. */
function contacts(day: TemplateExercise[], end: 'min' | 'max'): number {
  let n = 0;
  for (const x of day.filter((y) => isPlyometric(y) && !isUpper(y))) {
    n += x.defaultSets * parseRepRange(x.repRange)![end] * (perSideOf(x).amount ? 2 : 1) * (x.name === 'depth jump' ? 2 : 1);
  }
  return n;
}

const CONTACTS: Record<Level, [number, number]> = { beginner: [80, 100], intermediate: [100, 120], advanced: [120, 140] };

const all = [
  ...BUILTIN_TEMPLATES.map((t) => ({ ...t, days: t.days.map((d) => ({ name: d.name, notes: d.notes, exercises: d.exercises ?? [] })) })),
  ...WORKOUT_TEMPLATES.map((t) => ({ ...t, days: [{ name: t.name, notes: t.about, exercises: t.exercises }] })),
];
const templates = all.filter((t) => PLYOMETRIC.includes(t.id));

describe('plyometric templates', () => {
  it('are all checked here', () => {
    const listed = new Set(csv.map((line) => line.split(',')[0]!));
    expect(all.filter((t) => t.days.some((d) => d.exercises.some((x) => listed.has(x.name)))).map((t) => t.id)).toEqual(PLYOMETRIC);
  });

  for (const t of templates) {
    describe(t.name, () => {
      it('has only jumps and throws these checks know, and lifts', () => {
        const unknown = t.days.flatMap((d) => d.exercises).filter((x) => !isPlyometric(x) && !LIFTS.includes(x.name));
        expect(unknown.map((x) => x.name)).toEqual([]);
      });

      it('keeps foot contacts in the range for its level', () => {
        for (const d of t.days) {
          // A day of only throws and push-ups has none.
          if (d.exercises.every((x) => !isPlyometric(x) || isUpper(x))) continue;
          const [min, max] = CONTACTS[t.level];
          // The goal is the top of each rep range.
          expect(contacts(d.exercises, 'max'), d.name).toBeGreaterThanOrEqual(min);
          expect(contacts(d.exercises, 'max'), d.name).toBeLessThanOrEqual(max);
          // Where the text says to start: less, but still a session.
          expect(contacts(d.exercises, 'min'), d.name).toBeGreaterThanOrEqual(50);
        }
      });

      it('keeps reps low and rests long enough for the kind of jump or throw', () => {
        for (const x of t.days.flatMap((d) => d.exercises).filter(isPlyometric)) {
          const { min, max } = parseRepRange(x.repRange)!;
          const [reps, rest] = isDepth(x) ? [[2, 3], [120, 240]] : isLowLevel(x) ? [[8, 20], [45, 90]] : [[2, 6], [60, 180]];
          expect(min, x.name).toBeGreaterThanOrEqual(reps[0]!);
          expect(max, x.name).toBeLessThanOrEqual(reps[1]!);
          expect(x.restSeconds, x.name).toBeGreaterThanOrEqual(rest[0]!);
          expect(x.restSeconds, x.name).toBeLessThanOrEqual(rest[1]!);
          expect(x.supersetWithNext, x.name).toBeUndefined();
        }
      });

      it('leaves high intensity and landing on one foot to the harder levels', () => {
        if (t.level !== 'beginner') return;
        for (const x of t.days.flatMap((d) => d.exercises)) {
          expect(intensity.get(x.name), x.name).toBe('low');
          expect(oneFoot(x), x.name).toBe(false);
        }
      });

      it('jumps before it lifts', () => {
        for (const d of t.days) {
          const plyometric = d.exercises.map(isPlyometric);
          expect(plyometric, d.name).toEqual([...plyometric].sort((a, b) => Number(b) - Number(a)));
          expect(plyometric[0], d.name).toBe(true);
        }
      });

      it('says where to start, and that under the goal is fine, where it shows while training', () => {
        // A one-off's `about` becomes its notes. A program's isn't kept, so its jump days say it.
        const shown = 'weeks' in t ? t.days.filter((d) => contacts(d.exercises, 'max') > 0).map((d) => d.notes) : [t.about];
        expect(shown.length).toBeGreaterThan(0);
        for (const text of shown) {
          expect(text).toMatch(/start (jumps )?at the bottom of each range/);
          expect(text).toContain('under it is fine');
          expect(text).toMatch(/(leave|take) two (or three )?days/);
        }
      });

      it('says to leave days between sessions, and names a box or ball early', () => {
        expect(t.about).toMatch(/(leave|take|get) two (or three )?days (between|off|before)/);
        if (t.equipment.includes('plyo box') || t.equipment.includes('medicine ball')) {
          // Before the card cuts it off.
          expect(t.summary.slice(0, 80)).toMatch(/\bbox\b|medicine ball/);
        }
      });
    });
  }
});
