#!/usr/bin/env bash
# Rehearse entirely in temporary SQLite and IndexedDB stores. No backend.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=$(mktemp -d "${TMPDIR:-/tmp}/cutover.XXXXXXXX")
echo "Synthetic rehearsal files in $dir"

WORKOUT_CUTOVER_DIR="$dir" pnpm exec vitest run scripts/ios-library/cutover.test.ts
WORKOUT_CUTOVER_DIR="$dir" swift test --package-path ios/WorkoutKit \
  --filter 'PhoneBackupTests.testWebPhoneRoundTripTwice'
# Missing Swift output fails the replay, including an accidentally empty filter.
WORKOUT_CUTOVER_REPLAY="$dir" pnpm exec vitest run scripts/ios-library/cutover.test.ts
shasum -a 256 "$dir"/*.json
