# Reviewing offline training on iPhone

These four features share the local store and a common visual review.

| Feature | What to try |
| --- | --- |
| [Exercise history](exercise-history.md) | Filter Progress, open an exercise, compare sessions and return to an unsaved draft. |
| [Workout corrections](workout-corrections.md) | Correct a result from Progress, change a planned set count and undo an early finish. |
| [Files and settings](files-settings.md) | Review an Excel workbook before importing, export sets as CSV and change the calendar mark. |
| [Themes](themes.md) | Switch appearances, edit a palette and relaunch. Check that a unit change keeps the same theme. |

Use synthetic records in a signed-out store. The normal test runner discovers
the functional tests. On desktop, `pnpm test` includes the theme, history,
correction and file comparisons. Set `EXERCISE_PROGRESS_REPLAY_DIR` to
include the [Swift-generated exercise history](exercise-history.md#focused-checks).
The training Playwright run also parses the Swift workbook fixture with
the browser's XML reader and checks the converted program.
The visual scripts export disposable checkouts with
separate fixtures and do not change the normal UI test inventory.

## Reproduce the comparison

Run `python3 -B ios/VisualTests/test_exports.py` on desktop before sending
changes to Gaius. It applies each visual test's edits to a disposable copy
of the current Swift sources, including the weekly chart and body measurements
overlays that share the Progress screen.

On Gaius, run the scripts from a clean checkout with Xcode 27.3 (27C47)
and the iOS 27.3 (24C64) runtime. They create fresh iPhone 14 simulators,
render at 390 by 844 points and compare independent captures.
Keep the printed results directories. Each candidate also gets an
unfiltered accessibility audit.

~~~sh
bash ios/VisualTests/exercise_history.sh
bash ios/VisualTests/workout_correction.sh
bash ios/VisualTests/files_settings.sh
bash ios/VisualTests/theme.sh
~~~

Set `exercise`, `correction`, `files` and `theme` to the respective result
directories. A baseline exists for exercise history, Account and Calendar
at `f935cf9`. For new screens the gallery compares the web and iPhone
directly. The workbook comparison shows the web after import and iPhone
before confirmation. Calendar comparisons share the previous plain dot.

~~~sh
out=$(mktemp -d)
mkdir "$out/before" "$out/after" "$out/web"
cp "$exercise/before-first-png/"*.png "$files/before-first-png/"*.png "$out/before"
cp "$exercise/after-first-png/"*.png "$correction/after-first-png/"*.png \
   "$files/after-first-png/"*.png "$theme/first-png/"*.png "$out/after"
EXERCISE_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/exercise.config.ts
TRAINING_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/training.config.ts
THEME_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/theme.config.ts
python3 -B ios/VisualTests/training_gallery.py review "$out/after" "$out/before" \
    "$out/web" "$out/review.html" --revision "$(git rev-parse HEAD)"
~~~

The gallery builder needs Python with Pillow. It requires 28 history, 24
correction, 20 file and preference, and 12 theme images on each platform.
It checks 36 earlier native images and saves the source hashes in
`review-inventory.json`. Open `review.html` locally. Choose a screen,
compare text sizes and tap either image for a closer look. Use **Export
all notes** before moving the file or changing browsers.

## Reference checks

The 84 approved [iPhone references](../VisualTests/TrainingReferences/)
come from Gaius on iOS 27.3. The [manifest](../VisualTests/TrainingReferences/manifest.json)
records the source revisions, simulator settings and hashes of the reviewed
PNGs and their pixels. Compare a fresh run against this set from the
repository root.

~~~sh
python3 -B ios/VisualTests/training_gallery.py check "$out/after"
~~~

Missing images, extra images, wrong dimensions or changed RGB pixels fail
the check. The check never updates references. Review any changed images
with the owner before replacing them. Use web comparisons for
visual review, since the platforms render text and system controls
differently. Physical VoiceOver, chart scrubbing, Files providers, theme
changes at system appearance transitions and retained data after upgrades
still need checks on a device.
