# Offline exercise demo player

In the built-in how-to, add `ExerciseDemoPlayer(catalogKey: key)`. Pass the
canonical web library key from the how-to, including spaces or hyphens.
Keep text and navigation outside the player. An unsupported key renders
nothing. Switching keys resets the player. The button includes the equipment
variant when supplied. The existing synchronized WorkoutGuy target picks up the
Swift sources and resources without a project file change.

Only the small index is needed to show Play. On tap the app reads the selected
track, shared mannequin and required hardware from the local archive. Each
slice has a SHA-256 digest. Missing or damaged media and renderer setup failures
offer Retry. A missing index leaves the text-only experience. There is no audio
session, network loader, JavaScript, remote cache or video fallback.

Swift computes the web joint hierarchy, root and quaternion interpolation,
dual-quaternion palette, attachment transforms, equipment channels and cable
segments. Metal draws the original quantized mesh, with the shared body map
projected into its three UV charts by Core Graphics. The shader is bundled as
source and compiled locally through Metal on demand. This works without
installing the optional standalone Metal compiler. The camera uses the track
framing and the web elevation. Lighting approximates the web studio with
diffuse and specular shading. Materials and edge smoothing can differ from
Three.js.

The muscle atlas paints with the chosen theme's raised, accent, line, panel
and faint colors, as on the web, and is repainted only when one of them
changes. Playback keeps its position across a theme change.

The player runs at up to 30 updates per second. Playback suspends outside the
active scene or scroll viewport and restarts its clock on return. Seeking
pauses. The five non-looping tracks stop on the final sample and replay from
the beginning. Reduce Motion starts loops paused a quarter through and holds
at the end, pauses active playback when enabled and snaps angle changes.
Dragging and four labeled angle buttons share one orbit. VoiceOver gets the
exercise and variant, a position slider, selected angles and a play/pause
label. Confirm physical-device VoiceOver, thermal behavior and frame pacing
in the integrated how-to before release.

## Asset and pose checks

From the repository root with the existing web dependencies, Python 3.12
and Xcode on macOS, run the following focused checks.

```sh
nvm use
out=$(mktemp -d)
python3 -B ios/scripts/demo-assets.py
DEMO_OUTPUT="$out/web.json" pnpm exec vitest run --config ios/DemoTests/vitest.config.ts
swiftc -swift-version 6 ios/WorkoutGuy/ExerciseDemo/DemoScene.swift \
  ios/WorkoutGuy/ExerciseDemo/DemoPlayback.swift ios/DemoTests/Check.swift -o "$out/check"
"$out/check" "$out/web.json"
```

The packer reads only the GLBs and tracks referenced by `src/data/howtos/rig.json`.
It checks source names against content hashes, verifies the supported GLB
layout and repacks geometry and channels without resampling motion. After
intentional web media changes, regenerate with `--write` and inspect both
`demo-index.json` and `demo-media.bin`. The check without flags compares both
files byte for byte. The packer is specific to the shipped version 2 rig.

The comparison uses the actual web viewer and GLTFLoader with a stub for
unpainted canvas allocation. Six sample times include interpolation, the
endpoint and a second cycle. Across 64 demos the native test checks 384 poses,
6,528 world and skin matrices each, 1,656 equipment mesh transforms and 60
cable segments with absolute tolerance 0.0001. It also checks motion controls,
reduce motion, loop and hold behavior, damaged resources and retry.

## Simulator checks

Use a disposable booted iPhone 14 simulator with the [navigation pins](navigation.md),
and set `udid` to its identifier. Run from a clean committed revision. The
export installs a standalone host, a deliberately broken extra index entry
and UI tests in a temporary copy only. The original app shell stays unchanged.

```sh
out=$(mktemp -d)
src=$(python3 -B ios/DemoTests/export.py)
xcodebuild test -project "$src/ios/WorkoutGuy.xcodeproj" -scheme WorkoutGuy \
  -destination "id=$udid" -parallel-testing-enabled NO -derivedDataPath "$out/build" \
  -only-testing:WorkoutGuyUITests/DemoTests -resultBundlePath "$out/Demos.xcresult" \
  CODE_SIGNING_ALLOWED=NO
xcrun xcresulttool export attachments --path "$out/Demos.xcresult" --output-path "$out/attachments"
```

Inspect the `demo-*` attachments and the unfiltered accessibility audits for
the dark bench press, light face pull and large-text controls. The host also checks actual Metal
atlas pixels, motion and scrubbing of the rowing machine, angle selection,
background and foreground, replacing an exercise, retry, and text availability.
These component tests leave the surrounding how-to for integration review.
