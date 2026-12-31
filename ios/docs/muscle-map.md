# Progress muscle map

Select either side of a muscle on the front or back, or use its list button.
Select it again or tap blank space to clear it. The history shortcut jumps
to all dates. The list gives the same values and selection without requiring
color discrimination or precise taps. It includes muscles with no sets.

Progress uses the history reader's space, calendar and live log winners.
A newer skip can win. A removed exercise still names its past sets.
The offline catalog gives one credit for each primary group and half for
each helper, counting a group once. A cardio tag earns no credit of its own.
Warm-ups and stretches earn none. Unknown names are listed separately.
Total sets include cardio, unknown moves and stretches and exclude warm-ups.
The four shading bands start at zero, half, four and ten sets.

The week selector covers twelve Sunday weeks. The current week shows
last trained across all dates. Day changes, returning to the foreground
and significant time changes refresh dates. A week change clears the pick.
The simulator advances a synthetic day in a Debug test store without changing
the system clock. Check real midnight and VoiceOver on a phone separately.
See [weekly Progress](weekly-progress.md) for chart coverage. Signed in, exercises from the
[shared library](training.md#shared-exercise-library) count too, also while offline.

## Focused checks

Run from the repository root with the pinned Node version and pnpm.
The Vitest comparison calls the web winner, library, stats and heat functions.
Swift replays the same input against those recorded answers for all 19 groups.

```sh
nvm use
pnpm exec vitest run scripts/ios-library src/domain/bodyMap.test.ts src/domain/stats.test.ts src/ui/bodyPaths.test.ts src/ui/components/BodyMap.test.ts
swift test --package-path ios/WorkoutKit --filter 'Muscle|ExerciseLibraryTests|RepsOnly'
out=$(mktemp -d)
swiftc ios/WorkoutGuy/MuscleArt.swift ios/scripts/check-muscle-art.swift -o "$out/check"
"$out/check"
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/MuscleMapTests -only-testing:WorkoutGuyUITests/NavigationTests
```

For intentional upstream changes, `pnpm ios:library` regenerates catalog data
and the bundled quadratic curves from `src/ui/bodyPaths.ts`. Refresh the
separate weekly case with
`WRITE_MUSCLE_CASES=1 pnpm exec vitest run scripts/ios-library/muscle-map.test.ts`.
Inspect the generated diff before committing.

## Pinned visual review

Follow the [navigation pins](navigation.md) on Gaius. Run the two fixtures
serially. Each prints its own directory, captures both revisions twice and
runs the unfiltered candidate accessibility audit. Check the two PNG folders
per revision against each other with the gallery tool and an explicit
`--references` path. Keep each run's manifest and result bundle.

```sh
NAVIGATION_BASE=c82bfdb885979f20ccff8082638ccec0967f0f40 bash ios/VisualTests/navigation.sh
MUSCLE_MAP=1 bash ios/VisualTests/navigation.sh
```

The regular Press fixture checks all 20 states. Only four Progress images
should change against NavigationReferences. Keep the 18 separate
[controls references](controls.md) unchanged. The additional four Progress
states use dumbbell back squat to show glutes and quads at three sets and
adductors at 1.5. Both platforms log a synthetic one-off at 20 kg × 12
for three sets. The browser scrolls to the muscle section below its header.

To recreate the browser inputs, use fresh output paths. Playwright serves
the local app with sync disabled and blocks external requests.

```sh
out=$(mktemp -d)
NAVIGATION_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/navigation.config.ts
MUSCLE_MAP=1 NAVIGATION_WEB_DIR="$out/squat-web" pnpm exec playwright test -c ios/VisualTests/navigation.config.ts
```

The separate evidence branch contains ready-to-compare folders. Use Python
with Pillow to generate portable galleries. For fresh captures, substitute
each runner's before-1-png and HEAD-1-png folders and the local web paths.

```sh
e=ios/VisualTests/MuscleMapEvidence
out=$(mktemp -d)
python3 ios/VisualTests/gallery.py --navigation "$e/after" --before "$e/before" --web "$e/web" --gallery "$out/navigation.html"
python3 ios/VisualTests/gallery.py --muscles "$e/squat-after" --before "$e/squat-before" --web "$e/squat-web" --gallery "$out/muscles.html"
python3 ios/VisualTests/gallery.py --navigation "$e/after"
```

The last command reports differences against approved references and exits
nonzero while the new Progress images await review. Never promote automatically.
