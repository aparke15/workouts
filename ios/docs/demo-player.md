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

All 850 built-in exercises have a demo. Swift computes the web joint
hierarchy, root and quaternion interpolation, dual-quaternion palette,
attachment transforms, equipment channels and cable segments. Metal draws the
original quantized mesh, and Core Graphics paints the web's muscle outlines
onto its three UV charts. The packer exports those outlines from
`exerciseContours.ts`, so the projection is not repeated in Swift. The shader is bundled as
source and compiled locally through Metal on demand. This works without
installing the optional standalone Metal compiler. The camera uses the track
framing, elevation and three-quarter angle, and keeps the working side of a
one-sided exercise nearest in the side view. Lighting approximates the web studio with
diffuse and specular shading. Materials and edge smoothing can differ from
Three.js.

The muscle atlas paints with the chosen theme's raised, accent, line, panel
and faint colors, as on the web, and is repainted only when one of them
changes. Playback keeps its position across a theme change.

Version 3 tracks add *fixtures*: benches, stations, balls, bands and ropes
drawn from five shared shapes in `DemoFixtures.swift`. Each end is fixed, held
by a joint or on its own path. A tube with extra knots bends as one mesh.
Handles can also turn within a fixed grip. Floor work replaces the vertices of
either hand with its open shape once, on load.

Version 4 tracks also list when each hand is open, for a release and catch or a
hand-over-hand climb. The renderer prepares one vertex buffer for each set of
open hands in use and `DemoScene.pose` picks one from the position, so seeking
and looping need no extra state. Other demos keep a single buffer.

One-sided exercises highlight only the working limb. Both limbs share one
drawing, so its alpha channel marks those muscles and the shader applies the
accent to one side. A small pass first records which pixels the figure covers.
The shader uses it to fade the drawing before the silhouette. The web's
standing Muscle View is not part of this player.

The player runs at up to 30 updates per second. Playback suspends outside the
active scene or scroll viewport and restarts its clock on return. Seeking
pauses. The 222 non-looping tracks stop on the final sample and replay from
the beginning. Reduce Motion starts loops paused a quarter through and holds
at the end. The 55 jumps, throws, carries and similar movements that finish standing
open on a key pose instead, and still play from their setup. Reduce Motion also
pauses active playback when enabled and snaps angle changes.
Dragging and four labeled angle buttons share one orbit. VoiceOver gets the
exercise and variant, a position slider, selected angles and a play/pause
label. Confirm physical-device VoiceOver, thermal behavior and frame pacing
in the integrated how-to before release.

## Asset and pose checks

From the repository root with Node and the existing web dependencies, Python
3.12 and Xcode on macOS, run the following focused checks.

```sh
nvm use
out=$(mktemp -d)
python3 -B ios/scripts/demo-assets.py
DEMO_OUTPUT="$out/web.json" pnpm exec vitest run --config ios/DemoTests/vitest.config.ts
swiftc -swift-version 6 ios/WorkoutGuy/ExerciseDemo/DemoScene.swift \
  ios/WorkoutGuy/ExerciseDemo/DemoFixtures.swift ios/WorkoutGuy/ExerciseDemo/DemoPlayback.swift \
  ios/DemoTests/Check.swift -o "$out/check"
"$out/check" "$out/web.json"
```

The packer reads only the GLBs and tracks referenced by `src/data/howtos/rig.json`.
It checks source names against content hashes, verifies the supported GLB
layout and repacks geometry and channels without resampling motion. After
intentional web media changes, regenerate with `--write` and inspect both
`demo-index.json` and `demo-media.bin`. The check without flags compares both
files byte for byte. No workflow runs it, so check it after changing web media.
The packer is specific to the shipped rig and track versions 2 to 4.

The comparison uses the actual web viewer and GLTFLoader with a stub for
unpainted canvas allocation. Six sample times include interpolation, the
endpoint and a second cycle. Demos with changing hands add three around each
change, in reverse order. Across 850 demos the native test checks 5,136
poses, their world and skin matrices, equipment, cable segments, fixtures and
bent cords with absolute tolerance 0.0001. It also checks the vertices of every hand shape and which one each pose shows,
camera angles, motion controls,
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
atlas pixels, including the marks for one-sided work, motion and scrubbing of the rowing machine, angle selection,
background and foreground, replacing an exercise, retry, and text availability.
These component tests leave the surrounding how-to for integration review.
