import { addDay, addExercise, createProgram, setSupersetWithNext, tx, updateDay, type ExerciseInput } from './repo';
import type { IntervalTimer } from '../domain/intervals';
import { historyKey } from '../domain/library';
import type { Level, TemplateEquipment } from '../domain/templateInfo';
import type { DayType, ID, ProgramType, Progression, Unit } from '../domain/types';

/*
 * Built-in templates live in code, not the database: nothing is created until someone picks
 * one, so a new account starts empty and two phones never seed duplicates into a shared space.
 * Templates people save themselves are programs with isTemplate set, kept in their space.
 * One-off workouts have their own (workoutTemplates.ts).
 *
 * They're common, generic structures, not anyone's named program. What they hold to:
 *  - every main muscle at least twice a week where the days allow it;
 *  - big lifts first, with the longest rests; small ones last;
 *  - a superset pairs lifts that don't tire each other (push with pull, upper with lower), never
 *    two heavy barbell lifts;
 *  - double progression, so weight is only added once the work was done;
 *  - jumps hold to docs/plyometrics/README.md: a range of foot contacts a session for the level
 *    (plyometricTemplates.test.ts counts them), full rests, and before any lifting.
 */

/** An exercise as `addExercise` takes it, and whether it's supersetted with the one after it. */
export interface TemplateExercise extends ExerciseInput {
  supersetWithNext?: boolean;
}

const none: Progression = { type: 'none', increment: 0, unit: 'lb' };

/**
 * A weighted lift that goes up `add` lb once every set reaches the top of the range. Start weights
 * are left blank: they're personal, and the start weights step asks for them. A lift left blank
 * has no weight goals until it's given one.
 */
export const lift = (name: string, repRange: string, sets = 3, restSeconds = 90, add = 5): TemplateExercise => ({
  name,
  metric: 'weight_reps',
  repRange,
  defaultSets: sets,
  progression: { type: 'double_progression', increment: add, unit: 'lb' },
  restSeconds,
});

export const timed = (name: string, range: string, sets: number, restSeconds: number): TemplateExercise => ({ name, metric: 'time', repRange: range, defaultSets: sets, progression: none, restSeconds });

export const reps = (name: string, range: string, sets = 3, restSeconds = 60): TemplateExercise => ({ name, metric: 'reps_only', repRange: range, defaultSets: sets, progression: none, restSeconds });

/**
 * A medicine ball throw. The ball stays the weight you pick: a throw is for speed, so hitting the top
 * of the range is no reason for a heavier one, and nothing goes up by itself.
 */
export const toss = (name: string, repRange: string, sets = 3, restSeconds = 90): TemplateExercise => ({ name, metric: 'weight_reps', repRange, defaultSets: sets, progression: none, restSeconds });

/** A timer, run as one set. */
export const interval = (name: string, blocks: IntervalTimer['blocks'], opts: { repeat?: number; restBetween?: number; notes?: string } = {}): TemplateExercise => ({
  name,
  metric: 'interval',
  repRange: '1',
  defaultSets: 1,
  progression: none,
  restSeconds: 0,
  timer: { blocks, repeat: opts.repeat ?? 1, restBetween: opts.restBetween ?? 0 },
  ...(opts.notes ? { notes: opts.notes } : {}),
});

/** The reps or time are for each side. */
export const eachSide = (x: TemplateExercise): TemplateExercise => ({ ...x, perSide: { amount: true } });

export const withNote = (x: TemplateExercise, notes: string): TemplateExercise => ({ ...x, notes });

/** One set of each in turn, resting after the round. */
export const superset = (...xs: TemplateExercise[]): TemplateExercise[] => xs.map((x, i) => (i < xs.length - 1 ? { ...x, supersetWithNext: true } : x));

/** The catalog's romanian deadlift is a barbell one; with a dumbbell in each hand the weight is per side. */
export const dumbbellRdl = (range: string, sets = 3, restSeconds = 90): TemplateExercise => ({ ...lift('romanian deadlift', range, sets, restSeconds), perSide: { weight: true }, notes: 'with two dumbbells.' });

/** 45 seconds on, 15 off, four rounds. */
const circuit = (name: string) => timed(name, '45s', 4, 15);

export interface BuiltinTemplate {
  /** Stable: it's in the start weights link. */
  id: string;
  name: string;
  /** A sentence or two for the card. */
  summary: string;
  /** How to run it, for "what's in it". */
  about?: string;
  weeks: number;
  /** Strength if missing. */
  programType?: ProgramType;
  level: Level;
  /** Everything it needs; each exercise can be done with some of it (a test checks). */
  equipment: TemplateEquipment[];
  days: { name: string; type: DayType; exercises?: TemplateExercise[]; notes?: string }[];
}

const GYM: TemplateEquipment[] = ['barbell', 'dumbbell', 'cable', 'machine', 'bench', 'pull-up bar'];

export const BUILTIN_TEMPLATES: BuiltinTemplate[] = [
  {
    id: 'full-body-3',
    name: 'full body, 3 days',
    summary: 'three full-body days a week: squat, hinge, push and pull, spread over the week. the usual first program.',
    about:
      "rest a day between sessions (mon/wed/fri works). when every set reaches the top of its range, next week's goal goes up; the app does this for you once start weights are in. stop each set with a rep or two left.",
    level: 'beginner',
    equipment: GYM,
    weeks: 8,
    days: [
      {
        name: 'full body a',
        type: 'strength',
        exercises: [
          lift('back squat', '6-10', 3, 150, 10),
          lift('bench press', '6-10', 3, 120),
          lift('barbell row', '8-12', 3, 120),
          lift('leg curl', '10-15', 2),
          lift('lateral raise', '12-20', 2, 60),
          timed('plank', '30s-60s', 3, 60),
        ],
      },
      {
        name: 'full body b',
        type: 'strength',
        exercises: [
          lift('deadlift', '5-8', 3, 180, 10),
          lift('overhead press', '6-10', 3, 120),
          lift('lat pulldown', '8-12'),
          lift('walking lunge', '10-12', 2),
          lift('face pull', '12-20', 2, 60),
          reps('hanging leg raise', '8-15'),
        ],
      },
      {
        name: 'full body c',
        type: 'strength',
        exercises: [
          lift('leg press', '10-15', 3, 120, 10),
          lift('incline dumbbell press', '8-12'),
          lift('seated cable row', '8-12'),
          lift('hip thrust', '8-12', 3, 90, 10),
          lift('bicep curl', '10-15', 2, 60),
          lift('tricep pushdown', '10-15', 2, 60),
        ],
      },
    ],
  },
  {
    id: 'beginner-linear-3',
    name: 'beginner linear, 3 days',
    summary: 'a few big barbell lifts, three days a week, adding weight every week you get all your reps.',
    about:
      "every set is 5 reps. hit all of them and next week's goal goes up (more on squat and deadlift than the rest); miss one and you repeat the weight. start lighter than you think you need to. squat is every day, starting at the same weight on all three; each day goes up when you get all its reps. when you're repeating weights two or three weeks running, it's time for a full body or upper/lower program.",
    level: 'beginner',
    equipment: ['barbell', 'bench', 'pull-up bar'],
    weeks: 12,
    days: [
      {
        name: 'day 1',
        type: 'strength',
        exercises: [lift('back squat', '5', 3, 180, 10), lift('bench press', '5', 3, 180), lift('barbell row', '5', 3, 120), timed('plank', '30s-60s', 3, 60)],
      },
      {
        name: 'day 2',
        type: 'strength',
        exercises: [lift('back squat', '5', 3, 180, 10), lift('overhead press', '5', 3, 180), lift('deadlift', '5', 1, 180, 10), reps('chin-up', '5-10', 3, 120)],
      },
      {
        name: 'day 3',
        type: 'strength',
        exercises: [lift('back squat', '5', 3, 180, 10), lift('bench press', '5', 3, 180), lift('barbell row', '5', 3, 120), withNote(reps('glute hyperextension', '10-15', 2), 'no hyperextension bench? do back extensions on the floor.')],
      },
    ],
  },
  {
    id: 'full-body-2',
    name: 'short full body, 2 days',
    summary: 'two sessions a week that still cover everything, with supersets to save time. for busy weeks, or on top of a sport.',
    about:
      'leave two or three days between the sessions. in a superset, do one set of each, then rest; the pairs work different muscles, so neither holds the other back. gym too busy to hold two machines? do them one after the other. two days is enough to get stronger; three or four let you do more and grow faster.',
    level: 'beginner',
    equipment: ['barbell', 'dumbbell', 'cable', 'machine', 'bench'],
    weeks: 8,
    days: [
      {
        name: 'day 1',
        type: 'strength',
        exercises: [
          lift('leg press', '8-12', 3, 120, 10),
          ...superset(lift('dumbbell bench press', '8-12'), lift('seated cable row', '8-12')),
          ...superset(lift('leg curl', '10-15', 2, 60), lift('tricep pushdown', '10-15', 2, 60)),
          timed('plank', '30s-60s', 2, 45),
        ],
      },
      {
        name: 'day 2',
        type: 'strength',
        exercises: [
          lift('romanian deadlift', '8-10', 3, 120, 10),
          ...superset(lift('incline dumbbell press', '8-12'), lift('lat pulldown', '8-12')),
          ...superset(lift('goblet squat', '10-15', 3, 60), lift('lateral raise', '12-20', 3, 60)),
          reps('dead bug', '8-12', 2, 45),
        ],
      },
    ],
  },
  {
    id: 'upper-lower-4',
    name: 'upper/lower, 4 days',
    summary: 'upper body and lower body on alternate days, twice each a week: a heavier day and a lighter, higher-rep day for each.',
    about:
      'a common next step after full body. run it upper, lower, rest, upper, lower. the a days use lower reps on the main lifts; the b days have more single-leg, dumbbell and cable work. lower a is built around the squat, lower b around the deadlift.',
    level: 'intermediate',
    equipment: GYM,
    weeks: 8,
    days: [
      {
        name: 'upper a',
        type: 'strength',
        exercises: [
          lift('bench press', '5-8', 4, 150),
          lift('barbell row', '6-10', 4, 120),
          lift('overhead press', '6-10', 3, 120),
          lift('lat pulldown', '8-12'),
          ...superset(lift('skull crusher', '10-15', 2, 60), lift('bicep curl', '10-15', 2, 60)),
        ],
      },
      {
        name: 'lower a',
        type: 'strength',
        exercises: [
          lift('back squat', '5-8', 4, 180, 10),
          lift('romanian deadlift', '8-10', 3, 120, 10),
          lift('leg press', '10-15', 3, 120, 10),
          lift('leg curl', '10-15'),
          lift('calf raise', '10-15', 3, 60, 10),
          timed('plank', '30s-60s', 3, 60),
        ],
      },
      {
        name: 'upper b',
        type: 'strength',
        exercises: [
          lift('incline dumbbell press', '8-12'),
          lift('seated cable row', '8-12'),
          lift('dumbbell shoulder press', '8-12'),
          reps('pull-up', '5-10', 3, 120),
          lift('chest fly', '12-15', 2, 60),
          ...superset(lift('lateral raise', '12-20', 3, 60), lift('face pull', '12-20', 3, 60)),
        ],
      },
      {
        name: 'lower b',
        type: 'strength',
        exercises: [
          lift('deadlift', '4-6', 3, 180, 10),
          lift('bulgarian split squat', '8-12'),
          lift('hip thrust', '8-12', 3, 90, 10),
          lift('leg extension', '10-15', 3, 60),
          lift('seated calf raise', '12-20', 3, 60),
          reps('hanging leg raise', '8-15'),
        ],
      },
    ],
  },
  {
    id: 'push-pull-legs-6',
    name: 'push/pull/legs, 6 days',
    summary: 'pushing, pulling and legs, each twice a week. a lot of training: for people who can lift six days and recover from it.',
    about:
      "run it in order, then start again; take a day off after the six (or after any three when life gets in the way). the a days are heavier, the b days have more reps. two days off in a row? the next day is still the next one on the list.",
    level: 'advanced',
    equipment: GYM,
    weeks: 8,
    days: [
      {
        name: 'push a',
        type: 'strength',
        exercises: [
          lift('bench press', '5-8', 4, 150),
          lift('overhead press', '6-10', 3, 120),
          lift('incline dumbbell press', '8-12'),
          lift('lateral raise', '12-20', 3, 60),
          lift('tricep pushdown', '10-15', 3, 60),
        ],
      },
      {
        // The row is a seated one: deadlifts today and squats tomorrow are enough for the lower back.
        name: 'pull a',
        type: 'strength',
        exercises: [
          lift('deadlift', '4-6', 3, 180, 10),
          reps('pull-up', '5-10', 3, 120),
          lift('seated cable row', '8-12'),
          lift('face pull', '12-20', 3, 60),
          lift('hammer curl', '10-15', 3, 60),
        ],
      },
      {
        name: 'legs a',
        type: 'strength',
        exercises: [
          lift('back squat', '5-8', 4, 180, 10),
          lift('romanian deadlift', '8-10', 3, 120, 10),
          lift('leg press', '10-15', 3, 120, 10),
          lift('leg curl', '10-15'),
          lift('calf raise', '10-15', 4, 60, 10),
        ],
      },
      {
        name: 'push b',
        type: 'strength',
        exercises: [
          lift('dumbbell shoulder press', '8-12', 4),
          lift('dumbbell bench press', '8-12'),
          lift('chest fly', '12-15', 3, 60),
          lift('lateral raise', '12-20', 3, 60),
          lift('overhead tricep extension', '10-15', 3, 60),
          reps('dip', '6-12', 2, 90),
        ],
      },
      {
        name: 'pull b',
        type: 'strength',
        exercises: [
          lift('barbell row', '6-10', 3, 120),
          lift('lat pulldown', '8-12', 4),
          lift('dumbbell row', '8-12'),
          lift('rear delt fly', '12-20', 3, 60),
          lift('bicep curl', '10-15', 3, 60),
        ],
      },
      {
        name: 'legs b',
        type: 'strength',
        exercises: [
          lift('front squat', '6-10', 3, 150, 10),
          lift('hip thrust', '8-12', 3, 90, 10),
          lift('bulgarian split squat', '8-12'),
          lift('leg extension', '10-15', 3, 60),
          lift('seated calf raise', '12-20', 3, 60),
          reps('hanging leg raise', '8-15'),
        ],
      },
    ],
  },
  {
    id: 'dumbbell-full-body-3',
    name: 'dumbbells at home, 3 days',
    summary: 'full body three days a week with a pair of dumbbells and the floor. no bench, rack or machines.',
    about: "adjustable dumbbells are ideal. rest a day between sessions. when the top of a range gets easy and you can't go heavier, slow the lowering down to 3 seconds before adding reps.",
    level: 'beginner',
    equipment: ['dumbbell', 'bodyweight'],
    weeks: 8,
    days: [
      {
        name: 'home a',
        type: 'strength',
        exercises: [
          lift('goblet squat', '8-12'),
          lift('dumbbell floor press', '8-12'),
          lift('bent-over dumbbell row', '8-12'),
          dumbbellRdl('10-12'),
          lift('dumbbell shoulder press', '8-12', 2),
          reps('dead bug', '8-12', 3, 45),
        ],
      },
      {
        name: 'home b',
        type: 'strength',
        exercises: [
          lift('reverse lunge', '8-12'),
          reps('push-up', '8-15'),
          lift('single-arm dumbbell row', '8-12'),
          withNote(lift('dumbbell hip thrust', '10-15'), 'shoulders on a couch or step.'),
          lift('lateral raise', '12-20', 3, 60),
          timed('side plank', '20s-45s', 2, 45),
        ],
      },
      {
        name: 'home c',
        type: 'strength',
        exercises: [
          lift('dumbbell back squat', '8-12'),
          lift('arnold press', '8-12'),
          lift('single leg romanian deadlift', '8-12'),
          lift('rear delt fly', '12-20', 2, 60),
          lift('hammer curl', '10-15', 2, 60),
          timed('hollow body hold', '20s-40s', 3, 45),
        ],
      },
    ],
  },
  {
    id: 'bodyweight-3',
    name: 'no equipment, 3 days',
    summary: 'full-body strength three days a week with nothing but the floor: push, legs, back and core, in pairs.',
    about:
      "do a pair back to back, then rest. work toward the top of each range. too hard? make it easier (push-ups with your hands on a counter, fewer reps). too easy? lower for 3 seconds and pause at the bottom. the floor can't train pulling well: if you can get a bar or a pair of dumbbells, add pull-ups or rows.",
    level: 'beginner',
    equipment: ['bodyweight'],
    weeks: 8,
    days: [
      {
        name: 'floor a',
        type: 'strength',
        exercises: [
          ...superset(withNote(reps('push-up', '6-15'), 'hands on a counter or chair if 6 is too many.'), reps('split squat', '8-15')),
          ...superset(reps('single leg glute bridge', '8-15'), timed('plank', '30s-60s', 3, 60)),
          reps('superman', '10-15', 3, 45),
        ],
      },
      {
        name: 'floor b',
        type: 'strength',
        exercises: [
          ...superset(withNote(reps('pike push ups', '5-12'), 'hips high, head toward the floor: this one is for the shoulders.'), reps('bodyweight reverse lunge', '8-15')),
          ...superset(timed('reverse plank', '20s-40s', 3, 60), reps('bodyweight calf raise', '15-25')),
          timed('side plank', '20s-45s', 3, 45),
        ],
      },
      {
        name: 'floor c',
        type: 'strength',
        exercises: [
          ...superset(withNote(reps('close grip push ups', '5-12'), 'from the knees if 5 is too many.'), reps('cossack squat', '6-10')),
          ...superset(reps('single leg glute bridge', '8-15'), timed('hollow body hold', '20s-40s', 3, 60)),
          reps('superman', '10-15', 3, 45),
        ],
      },
    ],
  },
  {
    id: 'strength-cardio-5',
    name: 'strength + cardio, 5 days',
    summary: '3 full-body strength days, an open cardio day and a 4-round circuit, for 6 weeks. every day is filled in; add your own start weights.',
    level: 'beginner',
    equipment: [...GYM, 'bodyweight'],
    weeks: 6,
    days: [
      {
        name: 'strength a',
        type: 'strength',
        exercises: [
          lift('dumbbell back squat', '8-12'),
          lift('overhead press', '8-12'),
          lift('romanian deadlift', '8-12'),
          lift('lat pulldown', '10-15'),
          timed('plank', '30s-45s', 4, 60),
          reps('glute hyperextension', '12-20'),
        ],
      },
      {
        name: 'cardio a',
        type: 'cardio',
        notes: 'any steady cardio: a walk, hike, run, ride or class.',
        exercises: [timed('cardio of your choice', '20m-45m', 1, 0)],
      },
      {
        name: 'strength b',
        type: 'strength',
        exercises: [
          lift('bench press', '8-12'),
          lift('hip thrust', '8-12'),
          lift('pull-up negatives', '8-12'),
          lift('abduction machine', '10-15'),
          lift('seated cable row', '8-12'),
          timed('hollow body hold', '20s-30s', 4, 60),
        ],
      },
      {
        name: 'cardio b',
        type: 'cardio',
        notes: 'circuit: 45 seconds on, 15 off, through all ten moves. 4 rounds.',
        exercises: [
          circuit('jumping jacks'),
          circuit('crunches'),
          circuit('bodyweight squats'),
          circuit('high-plank shoulder taps'),
          circuit('mountain climbers'),
          circuit('russian twists'),
          circuit('jump squats'),
          circuit('dumbbell thrusters'),
          circuit('jump rope'),
          circuit('high knees'),
        ],
      },
      {
        name: 'strength c',
        type: 'strength',
        exercises: [
          lift('deadlift', '8-12'),
          lift('dumbbell row', '10-15'),
          lift('goblet squat', '8-12'),
          lift('face pull', '10-15'),
          lift('hammer curl', '8-12'),
          lift('adduction machine', '8-12'),
        ],
      },
    ],
  },
  // Plyometrics. They're strength programs, the closest of the three types. A goal is the top of its
  // range and jumps never go up by themselves, so each `about` says to start at the bottom. The
  // summary names a box or ball early: the card doesn't list equipment, and cuts it off after two lines.
  {
    id: 'first-jumps-2',
    name: 'first jumps, 2 days',
    summary: 'learn to land, then to jump: two short sessions a week, both feet, no equipment. small jumps, full rests.',
    about:
      "leave two or three days between sessions (mon/thu works). warm up first: 5 minutes of brisk walking, then some easy squats. the goal shown is the top of each range; start at the bottom and add a rep when every landing is quiet and still. the app won't add reps for you, and coming in under a goal is fine. rest the full time, and end a set when a jump gets lower or a landing gets loud. on top of leg training? jump first, or on another day.",
    level: 'beginner',
    equipment: ['bodyweight'],
    weeks: 6,
    days: [
      {
        name: 'land and hold',
        type: 'strength',
        notes: 'warm up first. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time, and end a set when a landing gets loud. leave two days before the next jump day.',
        exercises: [
          withNote(reps('vertical jump and stick', '3-5', 3, 75), 'hold every landing for 2 seconds.'),
          withNote(reps('broad jump and stick', '3-5', 3, 90), 'a short jump you can hold beats a long one you can\'t.'),
          reps('quarter-turn jump', '4-6', 2, 75),
          reps('pogo jump', '10-15', 2, 60),
          withNote(reps('lateral line hop', '8-12', 2, 60), 'count every landing.'),
        ],
      },
      {
        name: 'jump and land',
        type: 'strength',
        notes: 'warm up first. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time, and end a set when a landing gets loud. leave two days before the next jump day.',
        exercises: [
          withNote(reps('jump and reach', '3-5', 3, 90), 'stand still for a moment before each one.'),
          withNote(reps('lateral broad jump', '4-6', 3, 90), 'half to each side.'),
          reps('double-leg butt kick jump', '4-6', 2, 75),
          reps('pogo jump', '10-15', 2, 60),
          withNote(reps('front-to-back line hop', '8-10', 2, 60), 'count every landing.'),
        ],
      },
    ],
  },
  {
    id: 'jump-up-and-out-2',
    name: 'jump up and out, 2 days',
    summary: 'needs a low, sturdy box. one day for height, one for distance, for people who already jump and land well.',
    about:
      "leave two or three days between sessions (mon/thu works), and keep heavy leg work off the day before. warm up for 5 to 10 minutes, ending with a few easy jumps. every jump is a full effort, so take the whole rest; these aren't circuits. the goal shown is the top of each range: start at the bottom and add reps over the weeks. the app won't add them for you. once the top is easy, go a little higher or a little further, not both. end a set when height, distance or the landing gets worse.",
    level: 'intermediate',
    equipment: ['bodyweight', 'plyo box'],
    weeks: 6,
    days: [
      {
        name: 'up',
        type: 'strength',
        notes: 'warm up first. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time, and end a set when you lose height. leave two days before the next jump day.',
        exercises: [
          reps('pogo jump', '15-20', 2, 60),
          withNote(reps('depth jump', '2-3', 3, 180), 'use a low box. can\'t jump straight back up? do depth drops instead.'),
          withNote(reps('box jump', '3-5', 3, 120), 'step down, don\'t jump down.'),
          reps('repeated vertical jumps', '4-6', 3, 120),
          reps('split squat jump', '3-5', 2, 90),
        ],
      },
      {
        name: 'out',
        type: 'strength',
        notes: 'warm up first. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time, and end a set when you lose distance. leave two days before the next jump day.',
        exercises: [
          withNote(reps('power skip for distance', '8-12', 2, 75), 'count both legs.'),
          reps('repeated broad jumps', '3-5', 3, 150),
          withNote(reps('diagonal bound', '4-6', 3, 120), 'count both legs.'),
          withNote(reps('single-leg hop and stick', '3-4', 2, 90), 'hold every landing for 2 seconds.'),
          withNote(reps('lateral line hop', '12-15', 2, 60), 'count every landing.'),
        ],
      },
    ],
  },
  {
    id: 'jump-and-lift-3',
    name: 'jump and lift, 3 days',
    summary: 'jumps, then big lifts. needs a box, barbell, dumbbells, bench and pull-up bar. two lower-body days, one upper-body day between.',
    about:
      "keep the days in order with a day off after each (mon/wed/fri), so your legs get two or three days between jump days. warm up, jump while you're fresh, then lift. take the whole rest between jumps, and end a set when height, distance or the landing gets worse. for the lifts, when every set reaches the top of its range, next week's goal goes up once start weights are in. jumps don't go up by themselves: start at the bottom of each range and add reps when they stay sharp. stop each lift with a rep or two left.",
    level: 'intermediate',
    equipment: ['barbell', 'dumbbell', 'bench', 'pull-up bar', 'bodyweight', 'plyo box'],
    weeks: 8,
    days: [
      {
        name: 'jump up, squat',
        type: 'strength',
        notes: 'warm up first, and jump while you are fresh. start jumps at the bottom of each range: the goal is the top of the range, so coming in under it is fine. end a set when you lose height. then lift. leave two days before the next jump day.',
        exercises: [
          reps('pogo jump', '12-15', 3, 60),
          withNote(reps('box jump', '3-5', 4, 120), 'step down, don\'t jump down.'),
          reps('repeated vertical jumps', '3-5', 3, 120),
          withNote(reps('lateral line hop', '8-12', 2, 60), 'count every landing.'),
          lift('back squat', '4-6', 3, 180, 10),
          lift('romanian deadlift', '8-10', 3, 120, 10),
        ],
      },
      {
        name: 'upper body',
        type: 'strength',
        exercises: [
          withNote(reps('incline plyo push-up', '3-5', 3, 120), 'hands on a bench that can\'t slide.'),
          lift('bench press', '5-8', 3, 150),
          lift('barbell row', '6-10', 3, 120),
          lift('overhead press', '6-10', 3, 120),
          reps('pull-up', '5-10', 3, 120),
        ],
      },
      {
        name: 'jump out, deadlift',
        type: 'strength',
        notes: 'warm up first, and jump while you are fresh. start jumps at the bottom of each range: the goal is the top of the range, so coming in under it is fine. end a set when you lose distance. then lift. leave two days before the next jump day.',
        exercises: [
          reps('pogo jump', '15-20', 2, 60),
          withNote(reps('power skip for height', '8-12', 2, 75), 'count both legs.'),
          reps('broad jump and stick', '3-5', 4, 120),
          withNote(reps('lateral bound', '4-6', 3, 120), 'count both legs.'),
          lift('deadlift', '4-6', 3, 180, 10),
          lift('bulgarian split squat', '8-12', 3, 90),
        ],
      },
    ],
  },
  {
    id: 'cardio-base-3',
    name: 'cardio base, 3 days',
    summary: 'an easy day, an interval day and a longer day, any kind of cardio you like.',
    about:
      "easy means you can talk in full sentences. the goal is the top of each range; it's fine to finish under it in the first weeks and work up. on interval days, hard is hard but repeatable: you should finish all six, the last as fast as the first. at least 150 minutes of moderate movement a week is the usual health target, and walks on the other days count.",
    programType: 'cardio',
    level: 'beginner',
    equipment: ['bodyweight'],
    weeks: 8,
    days: [
      { name: 'easy', type: 'cardio', notes: 'walk, run, ride, row or swim, at a pace you can talk at.', exercises: [timed('cardio of your choice', '20m-30m', 1, 0)] },
      {
        name: 'intervals',
        type: 'cardio',
        exercises: [
          interval('intervals', [
            { kind: 'work', time: 300, label: 'warm up' },
            { kind: 'tabata', work: 120, rest: 120, rounds: 6, label: 'hard / easy' },
            { kind: 'work', time: 300, label: 'cool down' },
          ]),
        ],
      },
      { name: 'long', type: 'cardio', notes: 'the same easy pace, for longer.', exercises: [timed('cardio of your choice', '30m-45m', 1, 0)] },
    ],
  },
  {
    id: 'conditioning-3',
    name: 'conditioning, 3 days',
    summary: 'short, hard sessions: a tabata, an every-minute workout and a steady row between them.',
    about:
      'warm up for 5 minutes first: the tabata and the every-minute day start hard. on the every-minute day, do the reps at the top of each minute and rest the remainder. no kettlebell? swing a dumbbell or do jump squats. the steady row goes between the two hard days.',
    programType: 'cardio',
    level: 'intermediate',
    equipment: ['bodyweight', 'kettlebell', 'cardio machine'],
    weeks: 6,
    days: [
      {
        name: 'tabata',
        type: 'cardio',
        exercises: [
          interval('tabata: squats, climbers, burpees', [
            { kind: 'tabata', work: 20, rest: 10, rounds: 8, label: 'jump squats' },
            { kind: 'rest', time: 60 },
            { kind: 'tabata', work: 20, rest: 10, rounds: 8, label: 'mountain climbers' },
            { kind: 'rest', time: 60 },
            { kind: 'tabata', work: 20, rest: 10, rounds: 8, label: 'burpees' },
          ]),
        ],
      },
      { name: 'steady', type: 'cardio', exercises: [timed('rowing machine', '20m-30m', 1, 0)] },
      {
        name: 'every minute',
        type: 'cardio',
        exercises: [interval('every minute, 16', [{ kind: 'emom', every: 60, rounds: 16, label: 'swings / push-ups' }], { notes: 'odd minutes: 12 kettlebell swings. even minutes: 8-10 push-ups.' })],
      },
    ],
  },
  {
    id: 'mobility-3',
    name: 'mobility, 3 days',
    summary: 'three short routines of stretches and holds: hips and legs, spine and shoulders, and a full-body flow.',
    about:
      'breathe slowly and ease in; a stretch should never be sharp. holds marked / side are done on each side. stretching works best warm, so after a walk or a workout is a good time. when the four weeks are up, add a cycle in the editor and keep going.',
    programType: 'mobility',
    level: 'beginner',
    equipment: ['bodyweight'],
    weeks: 4,
    // A day is strength or cardio; in a mobility program the app shows "mobility" instead (dayTypeLabel).
    days: [
      {
        name: 'hips and legs',
        type: 'strength',
        exercises: [
          eachSide(timed('90/90 hold', '30s-60s', 2, 15)),
          eachSide(timed('pigeon stretch', '30s-60s', 2, 15)),
          eachSide(timed('kneeling hip flexor stretch', '30s-60s', 2, 15)),
          timed('frog stretch', '45s-60s', 2, 15),
          timed('deep squat hold', '30s-60s', 2, 15),
          eachSide(timed('standing calf stretch', '30s-45s', 2, 15)),
        ],
      },
      {
        name: 'spine and shoulders',
        type: 'strength',
        exercises: [
          timed('cat-cow', '45s-60s', 2, 15),
          eachSide(timed('thread the needle', '30s-45s', 2, 15)),
          eachSide(timed('thoracic bridge', '20s-30s', 2, 15)),
          timed('doorway chest stretch', '30s-45s', 2, 15),
          timed("child's pose", '45s-60s', 2, 15),
          eachSide(timed('cross-body shoulder stretch', '30s-45s', 2, 15)),
        ],
      },
      {
        name: 'full body flow',
        type: 'strength',
        exercises: [
          eachSide(timed("world's greatest stretch", '45s-60s', 2, 15)),
          timed('downward dog to low lunge', '45s-60s', 2, 15),
          timed('cobra stretch', '30s-45s', 2, 15),
          eachSide(timed('lizard stretch', '30s-45s', 2, 15)),
          eachSide(timed('wall hamstring stretch', '45s-60s', 2, 15)),
          timed('butterfly stretch', '45s-60s', 2, 15),
        ],
      },
    ],
  },
];

/** A pound increment as a sensible kilogram one: the nearest 1.25 kg, at least 1.25 (5 lb → 2.5 kg, 10 lb → 5 kg). */
export const kgIncrement = (lb: number): number => (lb > 0 ? Math.max(1.25, Math.round((lb * 0.45359237) / 1.25) * 1.25) : 0);

/** A template's progression in the account's unit. */
export const progressionIn = (p: Progression, unit: Unit | undefined): Progression => (unit === 'kg' && p.unit === 'lb' ? { ...p, unit: 'kg', increment: kgIncrement(p.increment) } : p);

/** A template's exercise as a record's fields, in the account's unit. (A superset is a link between records, made once they're there.) */
export function exerciseInput({ supersetWithNext: _, ...x }: TemplateExercise, unit: Unit | undefined): ExerciseInput {
  return { ...x, progression: progressionIn(x.progression, unit) };
}

export interface FromTemplateOptions {
  /** One to edit before creating it. */
  draft?: boolean;
  /** With `kg`, the template's pound increments become kilogram ones. */
  unit?: Unit;
  /** Week-1 weights by history key, in `unit`: every day that has the lift gets it. Blank or 0: no weight goals. */
  startWeights?: Record<string, number | undefined>;
}

/** Builds a new (non-template) program from a built-in template. */
export function createFromTemplate(tpl: BuiltinTemplate, name: string, opts: FromTemplateOptions = {}): Promise<ID> {
  return tx(async () => {
    const id = await createProgram({ name, weeks: tpl.weeks, isTemplate: false, draft: opts.draft, type: tpl.programType });
    for (const d of tpl.days) {
      const dayId = await addDay(id, d.name, d.type);
      const linked: ID[] = [];
      for (const x of d.exercises ?? []) {
        const startWeight = x.metric === 'weight_reps' ? opts.startWeights?.[historyKey(x.name, x.metric)] : undefined;
        const exerciseId = await addExercise(dayId, { ...exerciseInput(x, opts.unit), ...(startWeight ? { startWeight } : {}) });
        if (x.supersetWithNext) linked.push(exerciseId);
      }
      for (const exerciseId of linked) await setSupersetWithNext(exerciseId, true);
      if (d.notes) await updateDay(dayId, { notes: d.notes });
    }
    return id;
  });
}
