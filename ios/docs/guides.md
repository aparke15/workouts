# #121 · Offline exercise guides

The app calls `ExerciseGuide.find(_:)` with an
exercise name or catalog alias. The result supplies the canonical entry,
setup, steps, cues, mistakes, catalogKey and optional demoSearchURL. The
sheet passes the catalog key unchanged to
`ExerciseDemoPlayer(catalogKey:)`. The player owns support detection,
playback and resource cleanup. See [Offline exercise demo player](demo-player.md).

## Behavior

- From an exercise or swap form, the book beside a suggestion opens its
  guide without picking the name. A recognized name has a How to action.
  Custom names remain valid. The existing Use coaching cues action still
  fills only empty notes. The sheet has no save or pick callback.
- Program day rows, the active set's guidance area and expanded exercise
  history in Progress use the same sheet. Timers are excluded. Notes keep
  priority over inline cues. The guide sits below Log and Skip and owns no
  session, editor, timer or field state.
- The buttons only name a guide. `exerciseGuides()` shows it from outside
  the lists: at the app's root, in the editor and in the exercise history.
  A new sheet with such a button needs its own. On iOS 26, a sheet attached
  to a list row starts over when an alert above it closes, and the guide
  jumped back to the top.
- The sheet uses the order from src/ui/howto.tsx. Empty sections disappear.
  Steps have spoken numbers. Works uses the main muscle count and lists
  all remaining muscles. The external search needs a supplied HTTPS URL
  and a second confirmation. Cancel stays on the guide. No search URL is
  generated from a typed or shared exercise.
- Signed in, an exercise from the [shared library](training.md#shared-exercise-library)
  opens the same sheet with the how-to its author wrote, if it has one, and
  no demo. Your own says **Waiting for review** until it is approved. One that
  someone else suggested ends with **Report a problem**, an email to support
  with the exercise's name and library id.
- Stable selectors include guide.library, guide.suggestion.<catalog name>,
  guide.program.<record ID>, guide.workout, guide.progress.<name>,
  guide.name, guide.setup, guide.steps, guide.cues, guide.mistakes,
  guide.muscles, guide.search, guide.notice and guide.done. Append a
  zero-based index to a section ID to reach an instruction line.

## Gaius checks

Run from a committed, integrated checkout. The regular tests exercise
recognized names, aliases, custom text, cue filling, existing notes, swap
previews, program and workout entry, canceling outbound search and keeping
a typed set draft. Keep the HTTP launch guard enabled.

```sh
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/LibraryTests \
  -only-testing:WorkoutGuyUITests/GuideTests
ios/scripts/verify.sh
bash ios/VisualTests/guide.sh
```

The overlay compares the pre-guide editor with coaching cues expanded at
64f521b7d710961b2f272e27a2abc647ec6c7072 against the candidate guide sheet.
The old editor has no full guide. Its bottom capture includes the notes and
save area. Review the native changes in that context.

Use Xcode 27.3 (27C47), simulator SDK 27.3, runtime 27.3 (24C64),
Python with tarfile data filters and Pillow. The script creates a disposable
portrait iPhone 14, pins status, time, locale and appearance, and uses
UUID-scoped synthetic workouts. It runs each version twice, collects the
original PNG attachments, audits the candidate at the top and the end
and checks repeatability. The iOS 27.3 home indicator can change on the
first activation, so each capture presses Home, reactivates the app and
requires the whole frame to match across consecutive foreground visits.
The end audit starts at a whole row, a little past
the captured position, because the contrast check fails on text that the
header cuts to a sliver. It prints the results directory. Review
audit.xcresult and verify VoiceOver focus returns to the invoking control
after Done. Recheck the [controls](controls.md) and [navigation](navigation.md)
references unchanged.

The inventory has 16 names per pass, each 1170 × 2532 pixels.
`guide-{typical,long}-{dark,light}-{default,large}-{top,end}.png`
covers goblet squat and single-arm plate-loaded lateral raise, UIKit Large
and Accessibility 1. Playback stays in its unstarted state. No frame seek
or player-specific test hook is assumed. Check playback, pausing, teardown
and unsupported exercises with the player branch separately.

## Web comparison and gallery

Use the printed results directory as runs. The Playwright input opens the
real add-exercise sheet on the local-only app and blocks nonlocal traffic.
It checks that opening a guide requests no MP4, GLB or track. Web large
text uses 165% root size. Set GUIDE_SMOKE=1 without GUIDE_WEB_DIR for
a run without image output.

```sh
GUIDE_WEB_DIR="$runs/web" pnpm exec playwright test -c ios/VisualTests/guide.config.ts
python3 ios/VisualTests/gallery.py --guides "$runs/HEAD-1-png" \
  --before "$runs/before-1-png" --web "$runs/web" --gallery "$runs/guides.html"
```

Check the web and native text, muscles and controls together. The pixel
diff compares only native images. After checking repeatability, `guide.sh`
compares the candidate against the 16 images in
`ios/VisualTests/GuideReferences`. Its `manifest.json` records their review
status. The current set has the theme colors and the home indicator and
was approved in #208. A changed image fails the check. Review
the gallery and obtain approval before replacing any reference.
