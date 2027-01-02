# workout guy

A workout tracker. Programs and logs are saved on the phone first, so it works offline. With an account they are kept the same across phones and between trainer and client. The web app needs an account, the iPhone app doesn't.

## Language

### Spaces and records

**Space**:
A shared set of programs and logs that its members see. A phone shows one space at a time.
_Avoid_: workspace, room

**Space records**:
The records that belong to a space: programs, days, exercises, planned sets, logged sets, workouts and program states.
_Avoid_: records (on its own), space data

**Account records**:
The records that belong to a person and follow them across every space: body weight entries, account settings, saved timers and check-ins.
_Avoid_: personal records (that means PRs), personal data

**Record set**:
One of the two groups of records that sync on their own: space records or account records.

**Record kind**:
One type of synced record (programs, set logs, timers…): one table on the phone and one `kind` value in the cloud. Each belongs to one record set. All are defined in `src/domain/kinds.ts`. Every space record belongs to one program, and every space record kind is program structure, training log or program state.
_Avoid_: table (that's the storage), type

**Program structure**:
What a program plans: the program itself, its days, its exercises and their planned sets (the goals). In a trainer's space it is the trainer's, except the one-off workouts' program, which is the client's.
_Avoid_: template (that's a program kept for copying), plan (on its own)

**Training log**:
What training leaves behind: logged sets, finished workouts, workout notes and note replies. A program counts as trained in once it has a logged set, finished workout or workout note; a note reply doesn't count, since the trainer writes it.
_Avoid_: history, logs (on their own)

**Program state**:
Whether a program is active, up next, inactive or ended. The client chooses it. It is neither structure nor training, so a program export leaves it out.
_Avoid_: status (on its own)

**Program export**:
One program in a file: its structure and training log, not its state. Importing it always makes a new program. Its fields are a fixed file format, so a new record kind goes into it only by choice.
_Avoid_: backup (that's everything an account has), share

**Shown space**:
The one space a phone has loaded. Its space records are on the phone; other spaces' are not.
_Avoid_: current space, active space (a program is active, not a space)

**Space lifecycle**:
The module that decides the shown space and what a phone keeps when it changes: entering a space, switching to another, leaving one, being removed from one (or it being deleted), and forgetting everything on sign-out. It also keeps one account's records from the next when a session ends without a sign-out. It owns which settings go with the shown space, the account or the phone.
_Avoid_: session (that's the workout in progress), space manager

**Check-in**:
A client's weekly note on how the week felt: sleep, soreness and energy (1 to 5) and a line of text, one per Sunday-to-Saturday week. An account record: it stays the client's after they leave a trainer.
_Avoid_: survey, wellness log

**Share** (with a trainer):
A client's choice, per trainer, to let that trainer read some of their account records: body weight, and separately check-ins. Off until turned on; ends when turned off, or when the client leaves or is removed. One `body_shares` row per client and space, a flag per kind of data.
_Avoid_: permission, access

**Client overview**:
A trainer's card for one client: their programs and recent weeks summed up, and their latest shared check-in (this week's, else last week's), or that they don't share check-ins, or have none. A client whose space couldn't be read shows without the summary.
_Avoid_: dashboard, client summary (that's only the part summing up their space)

**Workout note**:
What the person training writes about one exercise in one week's workout (`exerciseNotes`). In a trainer's space only the client writes them; the trainer answers with a note reply.
_Avoid_: comment, log note (that's a set's note)

**Note reply**:
A trainer's answer to a client's workout note: one per exercise and week, no thread (`noteReplies`). Only the trainer writes it; the client sees it as "coach: …" under the note.
_Avoid_: comment, thread, feedback

**Exercise notes**:
The trainer's cues on one exercise in one program (`Exercise.notes`); shown above the how-to and win over it.

**How-to**:
The app's short, generic instructions for a library exercise (setup, steps, cues, mistakes). Not editable per program.
_Avoid_: tutorial, guide, demo

**Cue**:
One short line telling you what to focus on during a rep; appears in how-tos and, typically, in exercise notes.

**Demo link**:
The outbound "search for a demo" link on a built-in how-to.

**Workout in progress**:
The workout a phone is timing right now. It belongs to the space shown when it started: a switch keeps it, and leaving that space, being removed from it or its deletion clears it.
_Avoid_: session (except as `WorkoutSession` in code), current workout

**One-off workout**:
A workout the person chose that day, outside any program: exercises picked or typed as they go. Each space keeps them as days of one hidden program (id `one-offs`), which never shows in program lists; a client may add them to a trainer's space. One can start like an earlier one.
_Avoid_: ad-hoc workout, freestyle, custom workout

**Template**:
A program kept to start new ones from, never active and never trained. Built-in templates come with the app; saved templates are ones someone kept in a space, and they are space records. A built-in one has a level and the equipment it needs, which the picker filters by.
_Avoid_: preset, blueprint

**Workout template**:
A whole workout that comes with the app, to start as a one-off workout. Only built in: to do an earlier one-off again, start one like it.
_Avoid_: ready-made workout, quick workout

**Start weights step**:
The screen after picking a built-in template, with one field per lift (every day that has the lift gets it), filled in from history where there is some. Blank is allowed: that lift has no weight goals until it's given one.

**Level**:
Beginner, intermediate or advanced: the experience a built-in template or workout template suits. Not stored on what's made from it.

**Finished workout**:
A workout that was ended: it marks the calendar with its start, end and time spent. Its times can be fixed afterwards (say it was ended the next morning), or it can be deleted; its logged sets stay either way.
_Avoid_: completed session

**Skipped workout**:
A day of a program passed over for one week: every set planned on it is logged as skipped and none was done. The week can finish without it. Skipping makes no finished workout, so the calendar isn't marked (starting a workout and ending it with nothing done reads as skipped too, but does mark it). It can be unskipped until a later week has logs.
_Avoid_: missed workout (that's a planned day nobody logged), rest day

### Programs

**Set plan**:
One planned set of one exercise in one week of a program, with the goals (weight, reps or time) for it. A set plan with logs stays even when its exercise or set is removed, so the history keeps its goals.
_Avoid_: planned set (fine in prose), target, slot

**Goal set by hand**:
A goal someone chose for one set plan in place of the one the app works out (`override`), just that week or from then on. It carries the time it was last set or cleared (`overrideAt`), so when two phones meet, the later choice stays whichever phone worked its goals out last. See `docs/adr/0012`.
_Avoid_: manual goal, custom goal

**Regenerate**:
To bring every exercise's set plans back in line with its defaults and the logs so far: set plans are added, dropped or given new goals. Weeks already done (frozen weeks) and goals set by hand (overrides) stay as they are, and an ended program never regenerates. It happens after any change to a program that moves goals, whether made on this phone or pulled from another.
_Avoid_: recalculate, rebuild, refresh

**Program copy**:
A new program made from another's lasting shape, as of week 1: the same days and exercises (a swapped-out exercise's replacement takes its place; one added just this time, and a quick swap's week, stay behind), every set planned, start weights and goal changes kept or not, no logs or notes. Duplicating, saving as a template, starting from a saved program, starting the next program and assigning to a client are all copies. A copy into a client's space leaves the trainer's tags behind.
_Avoid_: clone, duplicate (that's one use of a copy)

**Program import**:
Every record of an exported program, history included (logs, notes, replies, swapped-out and deleted exercises), added as a new program under new ids. Not a copy: nothing is reset to week 1 or left behind.
_Avoid_: restore (that's a backup), copy

**Device copy**:
A phone's own version of a program, kept as a new program beside the server's when a first load can't settle the two ("keep both copies"). A program import of the phone's records, history included, named "… (device copy 2026-12-25)". It has no program state, so the server's current program stays. Its records' ids say what they were copied from (`devcopy-…`), so training in both programs counts once in the calendar, progress and client overviews.
_Avoid_: backup, duplicate

### Logging sets

**Superset**:
Two or more exercises next to each other on a day, done one set of each in turn. They share a `supersetId`; the same id on exercises that aren't next to each other makes separate supersets.
_Avoid_: circuit, giant set

**Round** (of a superset):
One set of each of its exercises that still has a set left. The rest comes after each round, not after each set.
_Avoid_: cycle, lap

**Rest**:
The countdown after a logged or skipped set, before the next one. A superset's rest is the longest any of its exercises asks for, once per round. There's no rest after the day's last set or, outside a superset, before a planned drop set, and an exercise with no rest stops any rest still running. Editing a set that's already logged leaves the rest as it is.
_Avoid_: break, recovery

### Progress

**Muscle group**:
One of the fixed values in `MUSCLES` (`src/domain/library.ts`). The library tags each exercise with up to six, main ones first. `cardio` is in the data but isn't on the body map. `shoulders` isn't divided into front, side and rear delts: it's for exercises that don't say which, and counts for all three.
_Avoid_: body part

**Main muscle**:
A muscle group an exercise mostly works. A library entry has one or more (`mains`, counted from the front of its muscles). A set counts in full for each of them and as half for the others. A plyometric's set counts as half for all of them.

**Plyometric**:
A jump, hop, bound or throw. The built-in library marks each with an intensity (`plyometric`: low, medium or high). It's a mark on the exercise, not a program type, day type or metric, and never syncs. Swaps only offer plyometrics for plyometrics, a new one starts with fewer reps and more rest, and more reps isn't a record.
_Avoid_: primary, target

**Body map**:
The front and back figure on the progress tab, each muscle group shaded by its sets in one week (warm-ups, cardio and stretches don't count toward muscles). Tapping a muscle group, or its row or chip in the list under it, picks it and reads its sets and exercises.
_Avoid_: heatmap (in UI copy), muscle chart

**Band**:
One of the four shade levels on the body map, by a muscle group's sets in the week: none, 0.5 to 3.5, 4 to 9.5, and 10 or more.

**Last trained**:
How many local calendar days ago a muscle group had its latest counted set in this space (any set that counts on the body map, including as a helping muscle; no minimum number of sets): "today", "yesterday", "N days ago", or "not yet". Shown as text only while viewing this week.
_Avoid_: recovered, ready, freshness, soreness

### Swaps

**Swap**:
Another exercise takes an exercise's slot in the program from the first week with nothing logged on it, for good. The old exercise keeps its history and name for the weeks it was done. If nothing was ever logged on it, it just becomes the other exercise.
_Avoid_: substitute, replace (a "permanent swap" when it needs telling apart from a quick swap is fine)

**Quick swap**:
Today's open sets of an exercise are done as another one, in this week only, because the planned machine is taken. Sets already logged stay where they were; the program and its later weeks are unchanged.
_Avoid_: swap for today (that's the button), temporary swap

**Planned exercise**:
The exercise in the program that a quick swap stands in for. A replacement swapped again still stands in for the same planned exercise.
_Avoid_: original, swapped-out exercise

**Replacement**:
The exercise a quick swap makes: one week long, in the planned exercise's slot, with its own logs, history and records under its own name. Swapped again with nothing logged on it, it just becomes the other exercise.
_Avoid_: substitute, swap (on its own)

**Give back**:
A replacement's open sets go back to the exercise it took them from, when it is unswapped (nothing logged on it yet) or the workout it was made in is discarded.
_Avoid_: revert, restore

### Sync

**Replicator**:
The module that keeps one record set the same on a phone and the server, last write wins per record (a set plan's goal set by hand is merged by its own time).
_Avoid_: sync engine, syncer

**Sync run**:
One pass of bringing a phone up to date with the server: its account records, then the shown space's records, then the shared exercise library. One runs at a time; asking for one during a run queues exactly one more. A run starts on launch, on coming back to the app or back online, every few minutes while the app is open, and shortly after an edit.
_Avoid_: sync loop, sync cycle, tick

**Pull cursor**:
How far a phone has pulled one record set: a server revision, stored with the record kinds it covers. Rows of kinds the app didn't know yet were never sent, so a phone that gains a kind in an update starts over once.
_Avoid_: sync timestamp, last sync (it's a revision, not a time)

**Catch-up**:
That one pull from the start after an update adds a record kind: rows up to the old cursor come down again, but only those of the new kinds are stored. Records already here, unpushed edits and refused records are left as they are.
_Avoid_: resync, full sync

**First load**:
The shown space's first pull (after a switch, or a new phone's first sync). It comes before anything goes up. When the last page is in, one transaction merges what came into the space, regenerates every program and ends it. Until then the space is loading: nothing of what's coming shows or can change, and no backup or restore is made from what's on the phone. With no programs of its own on the phone (a switch, a new phone), screens say the space is loading and pages go straight into the space, where nothing reads them yet. With programs of its own (made before signing in, restored from a backup), those stay usable, and so do new ones made meanwhile: pages are kept aside instead, and merge with the phone's copies by the usual pull rule. Closing the app or losing the connection partway leaves it loading, with what has come so far, and the next sync carries on from the pull cursor. A phone that held its space before first loads existed counts it as loaded. A catch-up isn't one.
_Avoid_: initial sync, bootstrap

**Trainer view**:
The module that reads, for a trainer, a client's space and what the client shares, without loading that space: client overviews, a client's programs, their shared body weight.
_Avoid_: trainer API, client reader
