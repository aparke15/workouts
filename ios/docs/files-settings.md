# File formats and account settings · #121

Account includes Excel program import, CSV export of every logged set,
default units, the calendar mark, the get-ready countdown and Workout tab
layout. These follow the web app (`src/import/xlsx.ts`,
`src/import/sheetProgram.ts`, `src/domain/stats.ts` `setsCsv`,
`src/ui/components/AccountSettingsCard.tsx`). See [themes](themes.md) for
appearance settings. These flows work signed out and
[signed in](phone-backups.md#signed-in-files-119).

## Try it offline

1. **Account → Program files → Import from Files** now accepts an Excel
   workbook (`.xlsx`) as well as a liftlog v1 JSON file. The program is
   named after the file. Each tab becomes a day: a sets-and-reps layout, a
   circuit layout ("move" and "rest" columns with a "repeat ×N" row), or a
   notes-only day. The review lists every tab, how it was read, and how many
   sets were logged and skipped. Nothing is saved before **Import as
   inactive**. The import runs in one transaction and checks that a
   complete phone backup still fits, like JSON imports do.
2. **Account → Spreadsheet export → Export every set (CSV)** writes
   `workout-sets-YYYY-MM-DD.csv`. It has one row per logged set, skips
   included, oldest first. Weights stay in the unit they were logged in.
   With nothing logged, the phone says so and writes nothing.
3. **Account → Preferences**:
   - **Units** (lb or kg). Body weigh-ins, templates and the bar and
     plates screen already followed this setting. New exercises now start
     in it once one has been chosen.
   - **Workout days on the calendar**: 14 colour dots, six preset emoji or
     your own single emoji.
   - Choose **Off**, **3s**, **5s** or **10s** for the get-ready countdown
     before interval timers and timed sets. Timers shares this setting.
   - Choose **By program** or **Combined** for the Workout tab. You can set
     this before you have multiple active programs. Once you have two or
     more, the picker on the Workout tab edits the same choice.

   Each choice saves at once. A storage failure offers **Retry**. If
   another change to the same setting landed first, the phone shows the
   current value instead of overwriting it.
4. The calendar draws the chosen mark under each trained day. On the
   selected day it follows the text colour, for contrast. Until a mark is
   chosen it keeps the plain dot, so existing calendar screenshots still
   match.

## Behaviour and limits

- **Reading .xlsx**
  - Only the cell values are read: cached formula results, shared, inline
    and rich-text strings, booleans (TRUE/FALSE), errors and numbers, as
    `readXlsx` reads them.
  - Unlike the browser, the phone bounds everything before reading:
    - at most 4,096 archive entries, 32 MiB per part and 64 MiB read in
      total
    - 200 tabs, 2,000 rows and 256 columns per tab, and one million cells
      in total
  - Every entry's CRC-32 is checked. Each entry must also inflate to exactly
    its declared size.
  - It refuses encrypted, multi-disk and zip64 archives, unknown compression
    methods, UTF-16 parts, and any `<!DOCTYPE` or `<!ENTITY`.
- **Converting.** The converter follows `sheetsToProgram` step by step,
  including the ID draw order and the estimated log dates. The result then
  goes through the ordinary program file validation (`previewProgramImport`)
  and is remapped to fresh IDs on import. The phone is stricter than web in
  these cases, where web would import:
  - Values no program can hold fail with "Nothing was imported". Examples
    are a fractional or above-50 set count, a "repeat ×51" row, a week past
    104, or names and notes over the limits.
  - The phone rejects an empty workbook or repeated week numbers on a
    training tab. A notes tab can still contain repeated headings.
  - Bounds include repeated shared strings and every row created by a
    circuit. Plans, logs, exercises, days and the program must all fit in
    the same backup. The converter stops before allocating excess sets.
  - File names longer than the 200-unit program name limit are shortened.
- **CSV**
  - Same columns, filters and quoting as `setsCsv` over the Progress input
    (`loadStatsInput`):
    - only live logs of live, non-template programs
    - only the newest log per planned set
    - exercises looked up including archived ones
  - Text a spreadsheet would run as a formula (`= + - @`, tab or CR) gets a
    leading apostrophe.
  - Dates and times are local. Rows are CRLF-terminated.
  - The export covers the space on screen, signed in or out, and not while
    that space is loading. It reads only, so it also works during a workout.
  - Web places this button in Progress. On iPhone it sits with the other
    export options in Account.
- **Preferences**
  - Each change rewrites one field of the `settings` record. The other
    fields survive, including plates, theme and any unknown future fields.
    Retry checks the original value even after the screen refreshes.
  - Account is available while browsing. Opening Timers or logging a
    workout temporarily hides the tabs. A running timer or timed set keeps
    its original countdown. Changing the delay for one interval set leaves
    the saved preference intact.
  - A tombstoned record starts fresh after it has been reviewed.
  - A review binds the space, the connection and the reviewed value of that
    field.
  - The default mark is the web's accent dot. iPhone shows the plain dot
    until a mark is saved.
- **Initial units** are kg for a new exercise and lb for a new weigh-in.
  Until the first explicit choice, Preferences explains each default.
  Choosing a unit applies it to both going forward. Existing exercises and
  recorded results keep their own units.

## Shared preferences

The [theme chooser](themes.md) appears in Preferences. Saving a calendar mark,
theme or default unit updates the same account row. A regression test changes
all three, relaunches and checks the initial unit for a new exercise.
Use the [combined gallery](offline-training.md) to check the updated Account
and Calendar screens alongside the original captures.

## Focused checks

All data is synthetic.

- **Web cases.** `pnpm exec vitest run scripts/ios-library/files-settings.test.ts`
  checks `ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/files-settings.json`.
  Set `WRITE_FILES_CASES=1` to rewrite it.
  - The workbook is built with fflate. Its tabs cover every cell type and
    the references `readXlsx` drops.
  - `sheetsToProgram`, `setsCsv`, `latestPerPlan` and `isMarkEmoji` are the
    real web functions.
  - The [browser comparison](../VisualTests/training.web.ts) runs the same
    compressed workbook through `readXlsx` and `sheetsToProgram`. It checks
    the cells, the whole program and three rejected inputs. Run it with
    `TRAINING_SMOKE=1 pnpm exec playwright test -c ios/VisualTests/training.config.ts -g 'workbook fixture'`.
- **Swift domain:** `FilesSettingsTests` in WorkoutDomainTests covers:
  - reader cells and the converter against web
  - rejected, damaged, encrypted and truncated archives, document types
    and limits
  - CSV across DST, ties and formula text
  - emoji validity, number formatting, and sheet import through SQLite
- **SQLite:** `AccountPreferenceTests.swift` in WorkoutKitTests covers:
  - defaults and rollback
  - field preservation and stale and invalid changes
  - reopening, other connections and account isolation
  - tombstones and the export scope
  - countdown and workout view, read back by Timers and the Workout tab,
    and stale after a change there
- **UI:** `FilesSettingsTests.swift` in WorkoutGuyUITests covers:
  - spreadsheet review, cancel, import, CSV export and relaunch
  - a damaged sheet
  - retry after a storage failure, then relaunch
  - a stale change
  - your own emoji
  - countdown and workout view, round trip with Timers, then relaunch
  - with two active programs, combined chosen on Account changes the
    Workout tab, the Workout tab picker changes Account back, and
    combined survives a relaunch
  - new exercises: kg before any choice, then lb with a 5 lb step, then kg
    again with 2.5
- **Visual:** `ios/VisualTests/files_settings.sh` compares f935cf9 (Account
  and calendar) with HEAD.
  - HEAD has five states in dark and light, at default and accessibility
    sizes:
    - Account with defaults
    - after choosing kg and 🔥
    - the calendar with an emoji mark
    - the calendar with a colour dot
    - the spreadsheet review
  - Each state is captured twice and the second pass is audited.

## Countdown and Workout layout comparison

The four new captures compare the read-only fields on `8db8e40` with the
editable choices. The candidate and web journeys start with five seconds
and By program, then select ten seconds and Combined. This comparison runs
separately from the 84 approved offline training references.

Run the native comparison on Gaius with Xcode 27.3 and the iOS 27.3
simulator. Set `files` to the results directory printed by the first command.

~~~sh
bash ios/VisualTests/files_settings.sh --preferences
web=$(mktemp -d)
TRAINING_PREFERENCES=1 TRAINING_WEB_DIR="$web" pnpm exec playwright test \
    -c ios/VisualTests/training.config.ts -g 'files preferences'
python3 -B ios/VisualTests/training_gallery.py review "$files/after-first-png" \
    "$files/before-first-png" "$web" "$files/preferences.html" \
    --revision "$(git rev-parse HEAD)" --preferences
~~~

Check that both choices are visible above the tabs in light and dark
appearances at both text sizes. Review any changed captures before
updating the approved references.

Compare a fresh run to the [four approved preferences captures](../VisualTests/TrainingReferences/preferences/manifest.json).
The iOS 27.3 rerun on `6e1f85c` matched the reviewed images from
`612c4ed` byte for byte. The check fails
for a missing, additional or changed image. It never updates a reference.
Keep running the original 84-image check separately.

~~~sh
python3 -B ios/VisualTests/training_gallery.py check "$files/after-first-png" --preferences
~~~
