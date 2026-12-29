import type { Equipment } from '../domain/library';
import type { Level } from '../domain/templateInfo';
import type { ProgramType } from '../domain/types';
import { dumbbellRdl, eachSide, interval, lift, reps, superset, timed, toss, withNote, type TemplateExercise } from './templates';

/*
 * Workout templates: whole one-off workouts that come with the app, for a day outside any program.
 * In code like the program templates (templates.ts), and built the same way; starting one is in
 * oneOff.ts. Each is a session that stands on its own: a full body one covers squat, hinge, push
 * and pull; a split one covers its part of the body from the big lift down to the small ones; a jump
 * one keeps to a number of foot contacts for its level.
 */

export interface WorkoutTemplate {
  /** Stable, kebab-case. */
  id: string;
  name: string;
  /** A sentence or two for the card. */
  summary: string;
  /** How to run it. It becomes the workout's notes, so it's there while training too. */
  about?: string;
  /** Strength if missing. */
  programType?: ProgramType;
  level: Level;
  /** Everything it needs; each exercise can be done with some of it (a test checks). */
  equipment: Equipment[];
  exercises: TemplateExercise[];
}

export const WORKOUT_TEMPLATES: WorkoutTemplate[] = [
  // ---------- full body ----------
  {
    id: 'full-body',
    name: 'full body',
    summary: 'one good session when you only get one: squat, press, hinge and pull, then a little extra.',
    about: 'warm up the first lift with two or three lighter sets. leave a rep or two in every set.',
    level: 'beginner',
    equipment: ['barbell', 'dumbbell', 'cable', 'machine', 'bench'],
    exercises: [
      lift('back squat', '6-10', 3, 150, 10),
      lift('bench press', '6-10', 3, 120),
      lift('romanian deadlift', '8-10', 3, 120, 10),
      ...superset(lift('lat pulldown', '8-12', 3, 60), lift('lateral raise', '12-20', 3, 60)),
      timed('plank', '30s-60s', 2, 45),
    ],
  },
  {
    id: 'machine-express',
    name: 'machine express',
    summary: 'full body on machines for when time is short: quick to set up, and easy to push hard on safely.',
    about: 'in a superset, do one set of each, then rest. machine taken? do them one after the other.',
    level: 'beginner',
    equipment: ['machine'],
    exercises: [
      lift('leg press', '10-15', 3, 90, 10),
      ...superset(lift('machine chest press', '8-12', 3, 60), lift('chest-supported machine row', '8-12', 3, 60)),
      ...superset(lift('leg curl', '10-15', 2, 60), lift('machine shoulder press', '8-12', 2, 60)),
    ],
  },
  {
    id: 'dumbbell-full-body',
    name: 'dumbbells only',
    summary: 'full body with a pair of dumbbells and some floor. works at home or in a packed gym.',
    about: "only one weight to hand? go slower and stop a rep or two short of failure, even if that's past the range.",
    level: 'beginner',
    equipment: ['dumbbell', 'bodyweight'],
    exercises: [
      lift('goblet squat', '8-12', 3, 90),
      ...superset(lift('dumbbell floor press', '8-12', 3, 75), lift('bent-over dumbbell row', '8-12', 3, 75)),
      dumbbellRdl('10-12', 3, 75),
      lift('dumbbell shoulder press', '8-12', 2, 75),
      reps('dead bug', '8-12', 2, 45),
    ],
  },
  {
    id: 'hotel-room',
    name: 'hotel room',
    summary: 'no equipment, just a patch of floor: three pairs covering push, legs, back and core.',
    about: 'do a pair back to back, then rest. too easy? lower for 3 seconds on every rep. too hard? push-ups with your hands on the bed.',
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      ...superset(reps('push-up', '8-15', 3, 45), reps('split squat', '8-15', 3, 45)),
      ...superset(reps('single leg glute bridge', '8-15', 3, 45), timed('plank', '30s-45s', 3, 45)),
      ...superset(reps('superman', '10-15', 2, 45), timed('mountain climbers', '30s-45s', 2, 45)),
    ],
  },
  {
    id: 'one-kettlebell',
    name: 'one kettlebell',
    summary: 'squat, press, row, swing and carry with a single kettlebell.',
    about: 'pick a bell you can press 6 times on your weaker side. swings come from the hips: hinge, snap, let it float.',
    level: 'intermediate',
    equipment: ['kettlebell'],
    exercises: [
      lift('goblet squat', '8-12', 3, 75),
      ...superset(eachSide(lift('one arm kettlebell shoulder press', '6-10', 3, 75)), eachSide(lift('one arm kettlebell row', '8-12', 3, 75))),
      lift('kettlebell swing', '12-15', 5, 45),
      eachSide(timed('suitcase carry', '30s-45s', 2, 45)),
    ],
  },
  // ---------- part of the body ----------
  {
    id: 'upper-body',
    name: 'upper body',
    summary: 'chest, back, shoulders and arms, as much pulling as pushing.',
    level: 'intermediate',
    equipment: ['barbell', 'dumbbell', 'cable', 'machine', 'bench'],
    exercises: [
      lift('bench press', '6-10', 3, 120),
      lift('barbell row', '6-10', 3, 120),
      ...superset(lift('dumbbell shoulder press', '8-12', 3, 90), lift('lat pulldown', '8-12', 3, 90)),
      ...superset(lift('bicep curl', '10-15', 2, 60), lift('tricep pushdown', '10-15', 2, 60)),
    ],
  },
  {
    id: 'lower-body',
    name: 'lower body',
    summary: 'a squat, a hinge and single-leg work, then hamstrings, calves and abs.',
    level: 'intermediate',
    equipment: ['barbell', 'dumbbell', 'machine', 'bench', 'pull-up bar'],
    exercises: [
      lift('back squat', '6-10', 3, 150, 10),
      lift('romanian deadlift', '8-10', 3, 120, 10),
      lift('bulgarian split squat', '8-12', 2, 90),
      lift('leg curl', '10-15', 2, 60),
      ...superset(lift('calf raise', '10-15', 3, 60, 10), reps('hanging leg raise', '8-15', 3, 60)),
    ],
  },
  {
    id: 'push',
    name: 'push',
    summary: 'chest, shoulders and triceps: two presses, then isolation work.',
    level: 'intermediate',
    equipment: ['barbell', 'dumbbell', 'cable', 'bench'],
    exercises: [
      lift('bench press', '6-10', 3, 120),
      lift('dumbbell shoulder press', '8-12', 3, 90),
      lift('chest fly', '12-15', 3, 60),
      ...superset(lift('lateral raise', '12-20', 3, 60), lift('tricep pushdown', '10-15', 3, 60)),
    ],
  },
  {
    id: 'pull',
    name: 'pull',
    summary: 'back, rear delts and biceps: one vertical pull, one row, then the small stuff.',
    about: "can't do 5 pull-ups? swap them for the lat pulldown or assisted pull ups.",
    level: 'intermediate',
    equipment: ['dumbbell', 'cable', 'bench', 'pull-up bar'],
    exercises: [
      reps('pull-up', '5-10', 3, 120),
      lift('seated cable row', '8-12', 3, 90),
      lift('dumbbell row', '8-12', 2, 60),
      ...superset(lift('face pull', '12-20', 3, 60), lift('bicep curl', '10-15', 3, 60)),
    ],
  },
  {
    id: 'glutes-hamstrings',
    name: 'glutes and hamstrings',
    summary: 'a thrust, a hinge and a single-leg squat, then leg curls and abductions.',
    about: 'pause for a second at the top of every hip thrust. on the split squat, lean forward a little to keep it in the glutes.',
    level: 'intermediate',
    equipment: ['barbell', 'dumbbell', 'machine', 'bench'],
    exercises: [
      lift('hip thrust', '8-12', 3, 120, 10),
      lift('romanian deadlift', '8-10', 3, 120, 10),
      lift('bulgarian split squat', '8-12', 2, 90),
      ...superset(lift('leg curl', '10-15', 3, 60), lift('abduction machine', '15-20', 3, 60)),
    ],
  },
  {
    id: 'arms-shoulders',
    name: 'arms and shoulders',
    summary: 'one press, then biceps with triceps and side delts with rear delts. dumbbells and a bench.',
    level: 'beginner',
    equipment: ['dumbbell', 'bench'],
    exercises: [
      lift('dumbbell shoulder press', '8-12', 3, 90),
      ...superset(lift('incline dumbbell curl', '8-12', 3, 60), lift('overhead tricep extension', '10-15', 3, 60)),
      ...superset(lift('lateral raise', '12-20', 3, 60), lift('rear delt fly', '12-20', 3, 60)),
    ],
  },
  {
    id: 'core',
    name: 'core',
    summary: 'brace, resist, then crunch: a short finisher, or a workout on its own.',
    about: 'quality over speed. when your lower back lifts off the floor or your hips sag, the set is over.',
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      reps('dead bug', '8-12', 3, 30),
      timed('side plank', '20s-45s', 2, 30),
      reps('reverse crunches', '10-15', 3, 30),
      timed('hollow body hold', '20s-40s', 2, 30),
    ],
  },
  // ---------- jumps and throws ----------
  // Foot contacts and rests as in templates.ts. A one-off's `about` is its notes, so it says when to jump again.
  {
    id: 'jump-basics',
    name: 'jump basics',
    summary: 'a first jump session with no equipment: hold the landings, then a few light hops. both feet the whole way.',
    about:
      "warm up for 5 minutes first. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time, and end a set when a jump gets lower or a landing gets loud. take two or three days off jumping afterwards.",
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      withNote(reps('vertical jump and stick', '3-5', 3, 75), 'hold every landing for 2 seconds.'),
      withNote(reps('lateral broad jump', '4-6', 3, 90), 'half to each side.'),
      reps('jump and reach', '3-5', 2, 90),
      reps('pogo jump', '10-15', 2, 60),
      withNote(reps('front-to-back line hop', '8-10', 2, 60), 'count every landing.'),
    ],
  },
  {
    id: 'box-jumps',
    name: 'box jumps',
    summary: 'drops, depth jumps and jumps onto a low, sturdy box, a few at a time. for people used to jumping.',
    about:
      "warm up for 5 to 10 minutes first. a low box is enough: the effort goes into the jump, not the box. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. step down every time. rest the full time, and end a set when a jump gets lower or a landing gets loud. take two or three days off jumping and heavy leg work afterwards.",
    level: 'intermediate',
    equipment: ['bodyweight', 'other'],
    exercises: [
      reps('pogo jump', '10-12', 2, 60),
      withNote(reps('depth drop', '2-3', 3, 120), 'land and hold still.'),
      withNote(reps('depth jump', '2-3', 3, 180), 'drops felt heavy? do another set of those instead.'),
      reps('box jump', '3-5', 4, 120),
      withNote(reps('lateral box jump', '4-6', 3, 120), 'half from each side.'),
      withNote(reps('alternating box push-off', '8-12', 2, 60), 'count both legs.'),
    ],
  },
  {
    id: 'side-to-side',
    name: 'side to side',
    summary: 'sideways bounds and single-leg landings, no equipment. for people who already land well on two feet.',
    about:
      "warm up for 5 to 10 minutes first, on a floor that doesn't slip. keep the knee over the toes when you land on one leg. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time, and end a set when you lose distance or balance. take two or three days off jumping afterwards.",
    level: 'intermediate',
    equipment: ['bodyweight'],
    exercises: [
      withNote(reps('lateral line hop', '15-20', 2, 60), 'count every landing.'),
      withNote(reps('lateral bound and stick', '4-6', 2, 90), 'count both legs. hold every landing for 2 seconds.'),
      withNote(reps('lateral bound', '4-6', 3, 120), 'count both legs.'),
      withNote(reps('single-leg hop and stick', '3-4', 2, 90), 'hold every landing for 2 seconds.'),
      withNote(reps('single-leg lateral line hop', '4-6', 2, 90), 'small hops. count every landing.'),
    ],
  },
  {
    id: 'throw-and-push',
    name: 'throw and push',
    summary: 'plyo push-ups, then throws and slams with a medicine ball. needs a solid wall and some room.',
    about:
      "warm up your shoulders and chest for 5 minutes first. pick a ball light enough to throw fast: if it's slow, it's too heavy. no partner needed. slam a ball that doesn't bounce much. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time, and end a set when the throws slow down. take two or three days before the next hard upper body session.",
    level: 'intermediate',
    equipment: ['bodyweight', 'other'],
    exercises: [
      reps('kneeling plyo push-up', '3-5', 3, 90),
      withNote(toss('medicine ball chest pass', '4-6', 3, 90), 'into the wall.'),
      eachSide(toss('medicine ball shot put', '3-5', 2, 90)),
      toss('medicine ball slam', '4-6', 3, 90),
      eachSide(toss('medicine ball cross slam', '3-5', 2, 90)),
    ],
  },
  {
    id: 'light-hops',
    name: 'light hops',
    summary: 'low, quick hops on both feet: short, easy and no equipment.',
    about:
      "march on the spot for a few minutes first. stay low and springy: quick feet, not high jumps. start at the bottom of each range: the goal is the top of the range, so coming in under it is fine. rest the full time; you should never be out of breath. it's easy on purpose, but still leave two days before a hard jump session.",
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      reps('pogo jump', '12-15', 2, 60),
      withNote(reps('front-to-back line hop', '10-12', 2, 60), 'count every landing.'),
      withNote(reps('lateral line hop', '10-12', 2, 60), 'count every landing.'),
      reps('quarter-turn jump', '3-5', 2, 60),
    ],
  },
  // ---------- cardio ----------
  {
    id: 'intervals-4x4',
    name: '4 × 4 intervals',
    summary: 'four hard 4-minute efforts with 3 easy minutes between. run, ride, row or climb.',
    about: "hard means too out of breath to talk, but able to do another one when you've done all four. keep all four at the same effort. the easy minutes are slow movement, not standing still.",
    programType: 'cardio',
    level: 'intermediate',
    equipment: ['bodyweight'],
    exercises: [
      interval('4 × 4 intervals', [
        { kind: 'work', time: 600, label: 'warm up' },
        // Its last easy 3 minutes are the start of the cool down.
        { kind: 'tabata', work: 240, rest: 180, rounds: 4, label: 'hard / easy' },
        { kind: 'work', time: 120, label: 'cool down' },
      ]),
    ],
  },
  {
    id: 'intervals-10x1',
    name: '10 × 1 minute',
    summary: 'ten hard minutes with an easy minute after each: a full interval session in 25 minutes.',
    about: 'hard is a pace you could hold for a few minutes, not a sprint. if the last two are much slower than the first two, start easier next time.',
    programType: 'cardio',
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      interval('10 × 1 minute', [
        { kind: 'work', time: 180, label: 'warm up' },
        { kind: 'tabata', work: 60, rest: 60, rounds: 10, label: 'hard / easy' },
        { kind: 'work', time: 120, label: 'cool down' },
      ]),
    ],
  },
  {
    id: 'bodyweight-circuit',
    name: 'bodyweight circuit',
    summary: 'five moves, 40 seconds on and 20 off, three times around. legs, push and core take turns.',
    about: 'march on the spot and swing your arms for a few minutes first. keep moving for the whole 40 seconds; slow down before you stop.',
    programType: 'cardio',
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      interval(
        'bodyweight circuit',
        ['squats', 'push-ups', 'reverse lunges', 'mountain climbers', 'jumping jacks'].flatMap((label) => [
          { kind: 'work' as const, time: 40, label },
          { kind: 'rest' as const, time: 20 },
        ]),
        { repeat: 3, restBetween: 60 },
      ),
    ],
  },
  // ---------- mobility ----------
  {
    id: 'full-body-stretch',
    name: 'full body stretch',
    summary: 'hips, hamstrings, chest and back, slow and easy. good after a workout or before bed.',
    about: 'ease into each one until it pulls, not hurts, and breathe out slowly.',
    programType: 'mobility',
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      eachSide(timed("world's greatest stretch", '30s-45s', 1, 15)),
      eachSide(timed('kneeling hip flexor stretch', '30s', 2, 15)),
      eachSide(timed('wall hamstring stretch', '30s', 2, 15)),
      eachSide(timed('pigeon stretch', '30s', 2, 15)),
      timed('doorway chest stretch', '30s', 2, 15),
      timed("child's pose", '45s-60s', 1, 15),
    ],
  },
  {
    id: 'desk-reset',
    name: 'desk reset',
    summary: 'undo a day of sitting: neck, upper back, chest and the front of the hips.',
    programType: 'mobility',
    level: 'beginner',
    equipment: ['bodyweight'],
    exercises: [
      eachSide(timed('neck side stretch', '20s-30s', 1, 10)),
      timed('cat-cow', '45s-60s', 1, 10),
      eachSide(timed('thread the needle', '30s-45s', 1, 10)),
      timed('doorway chest stretch', '30s', 2, 10),
      eachSide(timed('kneeling hip flexor stretch', '30s', 2, 10)),
      withNote(timed('deep squat hold', '30s-45s', 1, 10), 'hold on to a door frame if your heels lift.'),
    ],
  },
];
