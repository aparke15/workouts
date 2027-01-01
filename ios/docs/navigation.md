# #123 · Workout navigation

The four tabs follow the order in src/ui/components/ui.tsx. They share a
single TrainingModel and only appear with an idle local lineup. Tab selection
starts on Workout. Switching tabs resigns the keyboard and retains the form,
calendar selection, disclosure state and separate scroll views. Inactive pages
are excluded from touch and accessibility. History loads on first use and
refreshes using the existing store revision and time zone. The Workout tab
reads this week's workouts when it opens.

- Workout keeps the program tools and the Backups shortcut. Timers belongs
  to Workout. Active workouts, interval runs, timers and saved draft editing
  replace the tab shell. Returning from these flows rebuilds the browsing
  pages. Unsaved form values are retained across tab switches only.
- Progress shows the existing all-date exercise histories, top results and
  expandable sessions. Web weekly charts are outside this slice.
- Calendar owns the date picker, workout counts, time corrections and
  deletion. It shares one history read and editor presentation with Progress.
- Account has sign-in and [sync](auth-sync.md), backups, settings, and
  [trainers and clients](trainer-client.md). Without an account it says that
  workouts are stored on this iPhone. Canceling a
  backup returns to the presenting tab. A committed restore or file import
  through Backups returns to Workout. Existing store gates still apply.
- The 64 pt bar uses Midnight/Paper, selection marks and VoiceOver labels
  with selected traits. At accessibility sizes it shows icons with the large
  content viewer so long labels do not compete for width. Stable identifiers
  are tab.workout, tab.progress, tab.calendar, tab.account, workout.timers,
  workout.programs, workout.files, workout.oneOff, home.backups,
  account.backups and account.plates.

## Shortcuts on the Workout tab

These match the web's Workout tab, and reuse screens the iPhone already has.

- **Week strip** (`workout.week`). Sunday to Saturday of this week. Each day
  shows the calendar mark for the workouts done that day, and today is
  outlined. It is one button that opens Calendar on today. VoiceOver reads
  the count and the days, such as "1 workout, Friday".
- **Log weight** (`workout.logWeight`) sits beside the strip and opens the
  [weigh-in form](body-measurements.md). It is hidden while a trainer views a
  client, because weigh-ins belong to the person signed in.
- **Large text.** From X-Large up, with a current program, the row is below
  the program's days, so that it doesn't push **Start workout** off the screen
  of an iPhone SE. From XX-Large up, the strip is seven circles in a row of
  fixed height, without letters or dates. Touch and hold it for the large
  content viewer.
- **After a program ends** (`workout.finished`). For 14 days, if no program is
  current or queued, the tab says the program is done. It offers **Start next
  program** (`workout.startNext`), **Program results** (`workout.results`) and
  all programs. A client reads "Your trainer sets up what comes next." instead
  of the start button. After 14 days the tab goes back to its empty state.

`ProgramSchedule.justEnded(at:)` decides when a program has just ended, and
`WorkoutHistory.weekWorkouts` counts the week with the same rules as Calendar.

```sh
ios/scripts/verify.sh --filter 'WeekWorkoutsTests|JustEndedProgramTests'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/WorkoutWeekTests \
  -only-testing:WorkoutGuyUITests/ProgramLineupTests/testFinishedProgramOffersTheNextOneFromTheWorkoutTab
```

## Gaius

Use a clean committed candidate. Check the Xcode 26.3 build 17C529,
Swift 6.2.4, simulator SDK 26.2 and iOS 26.3.1 build 23D8133 pins.
Use a Python with tarfile data filters. Run the ordinary iPhone 17 tests
and the separate iPhone 14 visual matrix from the repository root.

```sh
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/NavigationTests
ios/scripts/verify.sh
bash ios/VisualTests/navigation.sh
```

The runner prints a results directory, exports the local baseline
97736fd3102afcf42727d980a519ba4b6c0792f9 and HEAD into temporary directories
and runs each twice on one disposable portrait simulator. The overlay
disables animations and fading indicators and pins the appearance. The
test sets US English, New York time, 1800000000000 ms and UIKit Large or
Accessibility 1, with a separate UUID-scoped offline database per fixture.
The final candidate audit uses performAccessibilityAudit without exclusions.
Review audit.xcresult for findings anywhere on screen. Simulator checks
still need device VoiceOver review.

Use the export manifests to map attachment names to PNG files in fresh
directories for before-1, before-2, HEAD-1 and HEAD-2. Expect 20 images per
pass, named navigation-{workout,progress,calendar,account,timers}-{dark,light}-{default,large}.png
at 1170 × 2532. Keep the manifests and revision details with the runs.
The navigation overlay lives outside regular test discovery. Also run the
[controls matrix](controls.md) on the candidate and require all its 18
approved native references to match. Those references remain separate.

## Web and gallery

The browser fixture uses a local-only Vite app and blocks nonlocal requests.
Workout, Account and Timers start empty. Progress and Calendar use one
completed one-off Press workout with three sets of 20 kg × 12. Before the
split, History contained both views, so Progress uses its lower section
and Calendar its top. Backups stands in for the old Account entry point.
Web large text uses a 165% root size. Compare structure and reachability
across platforms. Pixel diffs compare native renders only.

```sh
# Point runs at the four normalized Gaius directories described above.
out=$(mktemp -d)
NAVIGATION_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/navigation.config.ts
python3 ios/VisualTests/gallery.py --navigation "$runs/before-2" --references "$runs/before-1"
python3 ios/VisualTests/gallery.py --navigation "$runs/HEAD-2" --references "$runs/HEAD-1"
python3 ios/VisualTests/gallery.py --navigation "$runs/HEAD-1" --before "$runs/before-1" \
  --web "$out/web" --gallery "$out/navigation.html"
```

Use NAVIGATION_SMOKE=1 without NAVIGATION_WEB_DIR to check browser data
and routes without writing screenshots. The gallery requires Pillow.
The optional reference check uses `gallery.py --navigation "$runs/HEAD-1"`
and expects a separately approved NavigationReferences directory. It fails
on missing, extra or changed PNGs. Do not promote images automatically.
