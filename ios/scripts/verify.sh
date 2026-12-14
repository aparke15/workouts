#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

xcode-select -p
xcodebuild -version
swift --version
xcrun simctl list devices available

swift test --package-path ios/WorkoutKit
xcodebuild test -project ios/WorkoutGuy.xcodeproj -scheme WorkoutGuy \
    -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.3.1' \
    CODE_SIGNING_ALLOWED=NO
