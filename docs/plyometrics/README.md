# plyometric exercises

`plyometrics.csv` is the list: 108 exercises the catalog didn't have, each with an intensity, its
sources and a short description in our own words. `pnpm import-exercises
docs/plyometrics/plyometrics.csv` converts it to `src/data/exercises/plyometrics.json`, which keeps
only the name, how it's logged, muscles, equipment and intensity (`plyometric`). The descriptions are the checked mechanics to
write how-tos from; `docs/howtos/STYLE.md` still applies.

To change an exercise, edit the CSV and convert it again (a test compares the two).

## how they're logged

The `category` column decides: `plyometrics` is reps, `power` is weight and reps (medicine balls,
dumbbells, bars), `cardio` is time (three running drills). Sledgehammer swings are reps.
Height and distance have no field in the app.

`guessPerSide` catches names with "single-leg", "one-arm" and "split squat". It doesn't catch the
others done one side at a time: lateral skip, lateral box push-off, medicine ball shot put,
medicine ball cross slam and sledgehammer swing.

## sources

| code | source |
| --- | --- |
| FED | [free-exercise-db](https://github.com/yuhonas/free-exercise-db), public domain: its 63 "plyometrics" entries |
| SE | [Plyometric drills](https://cdn1.sportngin.com/attachments/document/0017/6517/Plyometric_Drills.pdf) (PDF) |
| CSCS1, CSCS2 | Achievable CSCS, plyometric drills [part 1](https://app.achievable.me/study/cscs/learn/program-design-and-technique-for-plyometric-training-plyometric-drills-part-1) and [part 2](https://app.achievable.me/study/cscs/learn/program-design-and-technique-for-plyometric-training-plyometric-drill-part-2) |
| BMP, BM, BMA | Brian Mac: [plyometrics](https://www.brianmac.co.uk/plymo.htm), [legs](https://www.brianmac.co.uk/legplymo.htm), [arms](https://www.brianmac.co.uk/armplymo.htm) |
| OTF | [20 plyometric moves](https://otfworkouttoday.com/exercises/list-of-plyometric-exercises/) |
| SFS | [Set For Set](https://www.setforset.com/blogs/news/plyometric-exercises-for-beginners) |
| ACE | [ACE, upper-body power moves](https://www.acefitness.org/resources/pros/expert-articles/5445/5-upper-body-power-moves/) |
| BBM | [Barbell Medicine](https://www.barbellmedicine.com/blog/best-plyometric-exercises/) |
| AFA | [Australian Fitness Academy](https://www.fitnesseducation.edu.au/blog/fitness/upper-body-plyometric-exercises/) |
| CJ | [Coach Johann](https://coachjohanncscs.com/strength-training/upper-body-plyometric-workouts/) |
| ISSA | [ISSA guide](https://www.issaonline.com/blog/post/the-essential-guide-to-plyometrics-plus-a-sample-workout) |
| BS | [BodySpec guide](https://www.bodyspec.com/blog/post/plyometrics_guide_benefits_exercises_safe_workouts) |
| WP | [Wikipedia](https://en.wikipedia.org/wiki/Plyometrics) |
| DAV | [Davies et al. 2015](https://pmc.ncbi.nlm.nih.gov/articles/PMC4637913/) |
| WEB | search results only: pop squat ([Fitness Volt](https://fitnessvolt.com/pop-squats/)), trap bar jump ([Rogue](https://www.roguefitness.com/theindex/movement-library/movement-demo-trap-bar-power-jumps), [Boxing Science](https://boxingscience.co.uk/trap-bar-jumps)), dumbbell squat jump (from the trap bar results) |

Sources disagree on some intensities (a tuck jump is low in one, medium in another). The column takes
the CSCS drill lists first, then the others; where none gave one, it's our judgement.

Thinly sourced, so check these against another reference when writing the how-to: wall plyo push-up
(DAV), medicine ball cross slam, dumbbell squat jump and dumbbell split squat jump (WP), fast skip
and wall sprint drill (FED only).

## already in the catalog

Left out of the list because the catalog has them, sometimes under another name:

| in the sources | in the catalog |
| --- | --- |
| squat jump | jump squats |
| box jump, front box jump, jump to box | box jump |
| standing long jump | broad jump |
| cycled split squat jump, scissor jump, jumping lunge | jump lunges, plyo lunge |
| skater hop | skaters |
| alternate-leg bounding | bounds |
| double-leg tuck jump, star jump, 180 jump | tuck jump, star jump, squat jumps 180 |
| plyo push-up, clap push-up | plyo push-up, clap push-ups |
| overhead slam, dead ball slam | medicine ball slam |
| rotational throw, scoop toss | medicine ball side throw |
| sit-up and throw, wall ball | sit-up and throw, wall ball |
| jump rope, burpee, burpee broad jump, mountain climber | the same |

Of these, the jumps and throws are marked with an intensity by hand: in `FIXES` in
`scripts/import-exercises.ts`, and jump squats in `library.ts`. Those are our judgement. Jump rope,
jumping jacks, burpees, burpee broad jump, mountain climber, wall ball and sit-up and throw aren't
marked: they're done as conditioning or as an ab exercise.

Left out for other reasons: isometric chest squeezes, kneeling arm drill, sprint-start technique and
strap rows (not plyometric), and straddle jumps, flying-start hops and sandpit jumps (named, but never
described).

## programming

For templates. The numbers are widely taught conventions, not one body's rule.
`src/db/plyometricTemplates.test.ts` holds the built-in ones to them: it counts every landing at the top
of the rep range (both legs of a set each side, two for a depth jump, none for throws and push-ups).

- **foot contacts a session**: 80-100 beginner, 100-120 intermediate, 120-140 advanced
  ([CPA paper](https://ojs.ub.uni-konstanz.de/cpa/article/view/6015/5496), citing Potach & Chu 2008).
  BodySpec starts people at 60 or fewer; Davies calls 50 low and 200 or more high.
- **between sessions**: 48-72 hours after hard ones (Davies). One to three sessions a week, and most
  say two for beginners.
- **reps a set** (OTF): low-level hops 8-20, full-effort jumps and bounds 2-6, throws 3-6, depth
  jumps 2-3. ACE uses 6-8 for throws.
- **rest between sets** (OTF): 45-90 s for low-level hops, 60-180 s for jumps and throws, 120-240 s
  for depth jumps.
- **order**: after a warm-up, before heavy or tiring work. Stop the set when height, distance or the
  landing gets worse.
- **progression**: land and hold before rebounding, two legs before one, low boxes before high. Add
  height or complexity, not both. The volume goes down as intensity goes up.
