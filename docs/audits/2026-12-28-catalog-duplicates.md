# Audit: duplicate exercises in the built-in catalog, 2026-12-28

All 742 entries of `BUILT_IN` were compared by name, how-to, muscles, equipment and metric, at `cf4f520`. This is a list to decide from. Nothing in the app has changed.

| | Groups | Entries that could go |
|---|---|---|
| 1. Safe to merge | 27 | 28 |
| 2. Probably merge | 25 | 26 |

Removing all of list 1 leaves 714 exercises, and lists 1 and 2 together leave 688.

"Same exercise" means the how-tos describe the same thing. They were probably written per name, so a name that means something else to you is a reason to fix the how-to rather than merge.

## What removing an entry does

Logged sets are never touched. An exercise in a program is free text, and `historyKey` works out which history it belongs to each time it's shown, so any choice here can be reversed.

| | Name becomes an alias of the kept entry | Name dropped with no alias |
|---|---|---|
| History and records, same metric | Joined with the kept entry: one chart, one set of records | Kept, but on a separate line under the old name |
| History and records, different metric | Kept on a separate line under the old name | The same |
| How-to and demo | The kept entry's | None |
| Muscles on the body map | The kept entry's, for past weeks too | None: its sets count toward nothing |
| Search and swap suggestions | The old name finds the kept entry | The old name finds nothing |
| Shared library | The name stays taken | Someone can suggest it again |

So use an alias, except where noted in list 2.

**Aliases only work on hand-written entries today.** `importedEntries` drops the field. That matters for every group marked "needs alias support" below: 21 of the 28 names in list 1 and 19 of the 26 in list 2 (two more there are better off with no alias). Either let imported entries carry aliases (the iPhone generator's `curatedCount` also relies on them not having any), or move the kept entry into `CURATED`, which also ranks it higher in search. For the other 12 names, adding the alias removes the imported entry by itself; a dry run confirmed it removes those 12 and nothing else, including on the plyometrics branch.

**Weight labels.** With no choice saved, "/ side" and the bar for the plates are guessed from the name, then from the library's equipment. Joined records compare the raw numbers, whatever the label. Start weight suggestions don't mix "each hand" weights with others. Groups where this matters are marked "weight label".

**Every removal also touches** the entry's line in `howtos.json`, its clip and 3D demo (every entry has both), and the iPhone's generated library, guides and demos (and `EquipmentIndex.swift` for barbell and dumbbell entries). Seven of the timed names are also listed in `exerciseMotion.test.ts`.

**Templates:** the only name in lists 1 and 2 that a template uses and that would go is `single-arm dumbbell row`, once, in "dumbbell full body, 3 days" (`templates.ts:366`). No workout template uses any of them.

**Metric:** the same within every group, except the two marked "metric differs".

## 1. Safe to merge

| Keep | Remove | Why it's the same, and why that name | Watch for |
|---|---|---|---|
| barbell row | bent-over barbell row | Same hinge, grip and pull. "Bent-over row" is already an alias of barbell row, which 6 template slots use. | |
| dumbbell row | single-arm dumbbell row | Both are one arm, braced on a bench. "Single arm row" is already an alias. | Template; weight label: the kept name shows weight per side, the removed one reps per side |
| dumbbell shoulder press | seated dumbbell shoulder press | The kept how-to is seated or standing, and "seated dumbbell press" is already an alias. | |
| overhead tricep extension | dumbbell tricep extension; seated dumbbell tricep extension | One dumbbell in both hands behind the head, seated or standing. The kept one is hand-written and used by templates. | Also covers a cable rope |
| elliptical | elliptical trainer | Same machine. | Body map: past sets lose their leg and lat credit, because elliptical lists only cardio |
| treadmill | treadmill running | The kept how-to is walk or run, and "treadmill run" is already an alias. | Body map: past sets lose their leg credit |
| chest-supported dumbbell row | dumbbell bench pull | Two dumbbells, face down on a low incline. The kept name says what it is. | Needs alias support |
| smith machine shoulder press | seated smith machine shoulder press | Both how-tos use an upright bench. | Needs alias support |
| cable front raise | straight-bar cable front raise | The kept how-to starts with a straight bar. | Needs alias support |
| halo | kettlebell halo | The kept one is a kettlebell or a dumbbell. | Needs alias support |
| dumbbell svend press | single dumbbell svend press | Both squeeze one dumbbell between the palms. | Needs alias support |
| dumbbell tricep kickback | tricep kick-back | Same movement; the removed name is also misspelled. | Needs alias support |
| preacher curl | barbell preacher curl | Both use a barbell. The short name matches "bench press" and is what people type. | Needs alias support |
| dumbbell wrist curl | bilateral dumbbell wrist curl | Both use two dumbbells, forearms on the thighs. | Needs alias support |
| dumbbell kickstand deadlift | double dumbbell kickstand deadlift | Both hold a dumbbell in each hand. | Needs alias support |
| kettlebell single leg deadlift | one-arm single-leg kettlebell romanian deadlift | One kettlebell, opposite the standing leg, same hinge. The shorter name. | Needs alias support |
| pistol squat | single leg squat | Free leg straight ahead, full depth, in both. Pistol squat is specific. | Needs alias support |
| banded seated hip abduction | leg pull apart | Seated, band above the knees, knees out. The removed name is unclear. | Needs alias support; its main muscle changes from abductors to glutes |
| renegade row | plank row | High plank on two dumbbells, alternating rows. The usual name. | Needs alias support |
| dumbbell side bend | standing oblique crunch | One dumbbell at the side, bend and come back. The removed one isn't a crunch. | Needs alias support |
| v ups | jackknife sit-up | Straight legs and torso meet in a V. | Needs alias support |
| lying leg raise | leg raise | Both lie on the back with straight legs. The kept name can't be confused with the hanging one. | Needs alias support |
| boat pose | v-sit | The how-tos match almost word for word. A gymnastics V-sit is a different, much harder hold. | Needs alias support |
| pike push ups | bodyweight overhead press | Hips high, head lowered ahead of the hands. A template uses the kept one. | Needs alias support |
| butt kickers | heel flicks | Jog on the spot, heel to glute. The usual name. | Needs alias support |
| glute kickback | donkey kick | On all fours, knee bent at 90 degrees, heel to the ceiling. Reps suit it, and it matches "glute kickback hold". "Donkey kick" is the better-known name if you'd rather rename. | **Metric differs:** donkey kick is weight and reps, so its history stays separate even with an alias. Needs alias support |
| jump lunges | plyo lunge | Switch legs in the air, land in the opposite lunge. The plain name. | **Metric differs:** time against reps, so histories stay separate. Needs alias support. See plyometrics below |

## 2. Probably merge

| Keep | Remove | The small difference | Watch for |
|---|---|---|---|
| overhead press | shoulder press | Shoulder press may also be seated. | The library files it as a related name on purpose, meaning "logged apart", so this reverses a choice |
| dip | chest dips | Chest dips lean further forward; the dip how-to offers both. | Keep "tricep dip" if you want the upright version apart |
| skull crusher | ez-bar lying triceps extension | EZ-bar only; skull crusher is any bar or dumbbells. | New entries get a straight bar for the plates instead of an EZ-bar |
| tricep pushdown | v-bar tricep pushdown | The attachment. The kept how-to is a bar or rope. | Loads vary a little by attachment |
| goblet squat | kettlebell squat | Kettlebell squat is one bell at the chest, or two racked. | Two-bell weights would mix in |
| close grip lat pulldown | v-bar lat pulldown | None if you use the V-bar, which the kept how-to lists first. | Needs alias support |
| close-grip ez-bar bench press | ez-bar bench press | Both grip the inner bends with elbows tucked. Only the listed main muscle differs (triceps, chest). | Needs alias support; past sets move from chest to triceps |
| machine chest press | chest press | Chest press is the machine or dumbbells, so it repeats two entries. A workout template uses the kept one. | **No alias:** it would mix dumbbell and machine weights in one set of records. Without one, past sets lose their muscles and how-to, so keeping it is reasonable too |
| reverse lunge | step-back lunge | Step-back lunge is the same lunge with a bar, dumbbells or nothing. A template uses the kept one. | **No alias:** it would mix barbell and dumbbell weights, and label old barbell weights "/ side". Without one, past sets lose their muscles and how-to |
| seated dip machine | plate-loaded seated dip machine | How the machine is loaded. | Needs alias support; loads don't carry between machines |
| ring row | rings inverted row | Rings inverted row is fully horizontal; a ring row can be any angle. | Needs alias support; the horizontal one is harder |
| ez bar pullover | bent-arm ez-bar pullover | Slightly more elbow bend. | Needs alias support |
| kettlebell pullover | floor kettlebell pullover | The floor shortens the stretch; the kept how-to is a bench or mat. | Needs alias support |
| dumbbell preacher curl | one arm dumbbell preacher curl | The kept how-to is one or both arms. | Needs alias support; weight label |
| kettlebell curl | double kettlebell bicep curl | The kept how-to is a pair, or one bell in both hands. | Needs alias support; weight label |
| single leg romanian deadlift | one-arm single-leg dumbbell romanian deadlift | The kept one is one dumbbell or two. A template uses it. | Needs alias support |
| kettlebell lunge press | kettlebell offset reverse lunge and press | One bell instead of one or two. | Needs alias support |
| dumbbell overhead carry | double dumbbell overhead carry | The kept one is one or two dumbbells. | Needs alias support |
| kettlebell overhead carry | double kettlebell overhead carry | The kept one is one or two bells. | Needs alias support |
| toes to bar | hanging pike | The pike stops with shins or ankles near the bar. | Needs alias support |
| single leg rdl hold | warrior iii | Same position; one is the yoga name. | Needs alias support |
| deep squat hold | garland pose | Same position, with palms pressed together. Two templates use the kept one. | Needs alias support; garland pose is marked a stretch, so its past sets would start counting toward muscles |
| kneeling hip flexor stretch | low lunge; half-kneeling hip flexor rock | Low lunge sinks a little deeper; the rock moves in and out of the stretch. Templates use the kept one. | Needs alias support |
| standing side bend | standing side bend flow | Moving from side to side instead of holding. | Needs alias support |
| thread the needle | thread the needle flow | Moving, and opening the arm to the ceiling between reps. Templates use the kept one. | Needs alias support |

## 3. Looks like a duplicate but isn't

| Entries | The difference |
|---|---|
| romanian deadlift, stiff leg deadlift | From the top with soft knees; from the floor with nearly straight legs |
| barbell row, pendlay row, bench pull | Hanging; dead stop on the floor; face down on a bench |
| bent-over dumbbell row, dumbbell row | Two arms unsupported; one arm braced |
| overhead press, seated barbell overhead press, push press, push jerk | Standing strict; back supported; leg drive; dropping under the bar |
| paused bench press, spoto press, floor press | Pause on the chest; pause above it; stop at the floor |
| chest fly, dumbbell fly, cable fly, pec deck | Chest fly is the general entry. The weights don't compare across equipment |
| bicep curl, barbell curl, seated dumbbell curl, strict curl | General entry; bar; seated; back against a wall |
| calf raise, standing calf raise, seated calf raise | General entry; standing machine; bent knees. Related names on purpose |
| leg curl, lying leg curl, seated leg curl | General entry and two different machines. Related names on purpose |
| leg press, horizontal, high-foot, wide-stance and close-stance leg press | Different machine or foot position |
| hammer curl, single-arm hammer curl, cross body hammer curl | Both arms; one arm; across the body |
| barbell pullover, bent arm barbell pullover | Nearly straight arms; elbows at 90 degrees, so more weight |
| dip, tricep dip, bench dips, weighted dips | Either lean; upright; feet on the floor; added weight |
| close grip push ups, diamond push ups | Hands narrower than the shoulders; hands touching |
| plyo push-up, clap push-ups | Hands leave the floor; with a clap, so higher |
| stability ball push-up, stability ball push-up (hands on ball) | Feet on the ball; hands on the ball |
| ring row, trx row, inverted row | Rings; straps; a fixed bar |
| pistol squat, shrimp squat, single-leg box squat | Free leg in front; behind; sitting to a box |
| bulgarian split squat, split squat, reverse lunge | Rear foot raised; both feet planted; stepping |
| side lunge, cossack squat | Step out and back; stay wide and shift deep |
| glute bridge, hip thrust | Back on the floor; back on a bench |
| back extension, glute hyperextension | Flat back; rounded upper back and toes out for the glutes |
| fire hydrant, glute kickback | Knee out to the side; heel up behind |
| banded lateral walk, banded sumo walk | Toes ahead; wide stance with toes out |
| clean, hang clean, hang power clean, muscle snatch | From the floor; from the knees; caught high; no rebend |
| crunches, sit-ups, decline crunch | Shoulder blades up; all the way up; on a decline |
| flutter kicks, scissor kicks | Up and down; crossing |
| hanging knee raise, captain's chair knee raise | Hanging from a bar; back and forearms supported |
| cat stretch, cat-cow | Held round; moving both ways |
| cobra stretch, sphinx pose, upward-facing dog | Hips down on the hands; on the forearms; thighs off the floor |
| wall hamstring stretch, legs-up-the-wall pose | A stretch; a rest position |
| jumping jacks, seal jacks, star jump | Arms overhead; arms across; one big jump |
| high knees, knee drive | Running; standing drives, one foot always down |
| barbell, dumbbell, kettlebell, ez-bar, cable, smith and band versions of one lift | The weights don't compare |

## Names to fix

**Renaming breaks history the same way as removing.** `historyKey` ignores only case and spacing, not hyphens or plurals, so even "v ups" to "v-up" needs the old name as an alias. All of these are imported entries, so they need alias support first. The new name also has to be changed in the how-to and demo keys.

Misspelled or badly worded:

| Now | Better | Why |
|---|---|---|
| tricep kick-back | goes in list 1 | "Kickback" is one word |
| straightup situp | straight-arm sit-up | Two misspellings, and unclear |
| situp and throw | sit-up and throw | |
| pushup walk | push-up walk | |
| curtsey lunges | curtsy lunge | |
| kettlebell turkish get ups | kettlebell turkish get-up | |
| muscle ups, v ups | muscle-up, v-up | "Ring muscle-up" already has the hyphen |
| l sit | l-sit | "Hanging l-sit" and "ring l-sit" have the hyphen |
| side lying hip adduction | side-lying hip adduction | The hold version has the hyphen |
| chest supported dumbbell shrug | chest-supported dumbbell shrug | The rows have the hyphen |
| bent arm barbell pullover | bent-arm barbell pullover | The EZ-bar one has the hyphen |
| ez bar pullover, ez bar reverse grip row, ez bar spider curl | ez-bar ... | The other EZ-bar entries have the hyphen |
| behind the neck press | behind-the-neck press | The pulldown and pull-up have hyphens |
| rings inverted row | ring inverted row | If it stays |
| military plank | plank up-down | It goes from forearms to hands and back; the name suggests a hold |
| decline bench press | decline dumbbell bench press | It's the dumbbell one, but a bare "bench press" means barbell here |
| step up lunges | reverse lunge to step-up | That's what the how-to describes |
| ball pike | stability ball pike | The other entries name the ball |
| knee drive | standing knee drive | |
| triceps dip hold on dip bars | dip hold | The how-to allows locked arms, which isn't a triceps dip hold |

Inconsistent, only worth doing in one pass:

- "push ups" and "pull ups" without the hyphen: archer, close grip, deficit, diamond, handstand, knee, pike, pseudo planche, wall and wide grip push ups; archer, assisted, band assisted, neutral grip, scapular and wide grip pull ups.
- "single leg" and "single-leg", "one arm", "one-arm", "single arm" and "single-arm", "close grip" and "close-grip", and "tricep" and "triceps" are mixed throughout.

## The same movement logged two ways

Reps and a timed hold. These look deliberate, so leave them:

- bird-dog, bird dog hold
- dead bug, dead bug hold
- clamshells, clamshell hold
- side-lying hip abduction, side-lying hip abduction hold
- side lying hip adduction, side-lying hip adduction hold
- glute kickback, glute kickback hold
- glute bridge (weight and reps), glute bridge hold
- single leg glute bridge, single-leg glute bridge hold
- single-leg hip thrust, single-leg hip thrust hold
- side plank with leg lift, side plank leg lift hold
- copenhagen plank raises, copenhagen plank
- reverse tabletop hip pulses, reverse tabletop hold
- bodyweight calf raise, calf raise hold
- split squat, isometric split squat
- squat pulse, squat hold
- back extension, hyperextension bench hold
- superman, locust pose (arms ahead, arms at the sides)
- bench dips, triceps dip hold on bench
- hanging knee raise, hanging tuck hold
- hanging leg raise, hanging l-sit
- kettlebell curl (weight and reps), kettlebell curl iso hold

The same moving exercise under two metrics, which doesn't look deliberate: jump lunges and plyo lunge, donkey kick and glute kickback. Both are in list 1.

Entries whose metric looks wrong for what they are: inverted row and pull-up negatives (weight and reps, but bodyweight); deficit squat and step up lunges (reps only, but done with weights).

## The plyometrics branch

No merge here removes or clashes with any of the 108 exercises on `feat/plyometric-exercises`. Only jump lunges and plyo lunge affect it:

- Its README lists both as the reason "cycled split squat jump" was left out, so that row needs editing.
- Its jumps are logged as reps, and plyo lunge is the only version of this one in reps. If plyometric templates will want it in reps, keep plyo lunge, or change jump lunges to reps, which would split its history.
- Its "split squat jump" is different (the same foot stays in front) and should stay.

## Unsure

- **Boat pose and v-sit, single leg squat and pistol squat:** the same here because of their how-tos. Someone may use the second name for something else.
- **Dumbbell row and single-arm dumbbell row:** the same exercise, but "dumbbell row" is guessed as two dumbbells and doesn't show reps per side. Fix that guess with the merge.
- **Jump lunges and plyo lunge:** depends on whether you want both time and reps.
- **Shoulder press:** kept apart on purpose until now.
- **Chest press and step-back lunge:** they cover several kinds of equipment, so past weights can't be sorted out.
- **Low lunge, warrior iii, garland pose and the two "flow" stretches:** fine to keep if you want the yoga names or the moving versions apart. These are the weakest in list 2.
- **Standing leg lift** isn't in either list. Its how-to is a cable or band lift "forward, side, or back", so it overlaps banded standing hip abduction and cable glute kickback without matching either. Give it one direction, or drop it.
