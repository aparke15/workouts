# Exercise how-to animations — implementation plan

Proposed follow-up to [Phase 27](phase-27-exercise-how-tos.md) · [Prototype results and reproduction](phase-27-animation-spike.md)

> **Status (13 December 2026).** Steps 1, 3 and 4 shipped as phase 40 Slices 1–3 (#112).
> Phase 40 has since adopted the **Shared-Rig WebGL 360°** architecture, which lifts this plan's
> "no browser 3D engine" constraint. A lazily loaded viewer renders a shared quantized rig plus
> per-exercise skeletal tracks, under the same strict CSP (no WASM, no `blob:` workers). The
> MP4 clips described here remain as the fallback path. Steps 2 and 5 (review, verification and
> expansion) carry over with device validation gates added. The current plan is
> [phase 40's suggested slices](phase-40-animated-exercise-how-tos.md#suggested-slices). This
> document is otherwise kept as written.

**First deliverable.** Rebuild the curl from a clean checkout, fix the silhouette and grip,
and show it behind a “play demo · dumbbells” button in the existing how-to. Prove it works
offline after one play on an installed iPhone and Android PWA. Then add the other four studies.
A missing, slow or broken animation must never delay the written instructions or logging a set.

Before enabling this for everyone, record the exception to [exercise videos as a non-goal](../../workouts-plan.md#non-goals)
for short, original illustrations of built-in exercises. Keep the Phase 27 text and outbound
demo link available throughout the pilot. No user uploads, new account data, sync changes,
runtime AI, browser 3D engine or video player dependency.

## 1. Preserve and refine the generator

**First PR · authoring only.** Retrieve the [prototype archive](phase-27-animation-spike.md#prototype-handoff).
Bring the license-cleared source scripts, dependency pins and a README into a proposed
`tools/exercise-animation/` directory. Leave environments, intermediate PNGs, Blender backups,
GIFs and review players out of the web build. Keep editable scenes in a versioned asset store if
they contain hand edits. Record the source revision and asset location with each export.

- Replace the copied TypeScript snapshot and regex parsing with a small Node exporter of
  `BODY`, `HEAD`, `SHIN` and `SHAPES` from [bodyPaths.ts](../../src/ui/bodyPaths.ts).
  Pass structured JSON to Python. Fail on missing IDs. Update original curves through
  [body-art.ts](../../scripts/body-art.ts) so the static and moving figures stay aligned.
- Split `build.py` into shared figure, equipment, camera and movement code. Replace numeric
  exercise indexes with stable IDs. Store pose parameters, contact targets, camera, timing,
  highlighted regions and equipment variant per movement. Keep Python out of `pnpm build`.
- Use the curl to refine the hand around the handle, soften the shoulder and elbow seams and
  check contour stability at full flexion. Compare the existing object rig with a continuous
  skinned arm only if the seams persist. Render at twice the target resolution and downsample
  as an experiment. Compare edge shimmer, time and encoded bytes at 320 CSS pixels.
- Keep one dark, self-contained illustration panel across themes for the pilot. Derive
  highlight colors from the default theme. Keep body-map contours legible on a dim screen.
  Confirm the figure, weight and ground remain distinguishable in every app theme.
- Generate a review sheet with start, quarter, midpoint and return poses plus a real-time
  loop next to the front/back map. Compare contacts from a second camera during review.
  Allow full-cycle keyframes for alternating, ballistic or one-way movements. Use a still
  or setup sequence for holds if a loop would imply movement.

**Exit check.** A second developer can reproduce the curl with documented commands, review
the poses and generate the MP4 without installing Blender in the PWA build environment.

## 2. Agree on what each clip demonstrates

Review the five clips against the actual [written instructions](../../src/data/howtos/howtos.json)
and [catalog](../../src/domain/library.ts). The prototype selects some assisting muscles too.
For example, bench press highlights chest and triceps while the catalog calls chest primary.
Use `mainMuscles(entry)` as the default. Permit a reviewed supporting region from
`entry.muscles` when it adds information. Keep the existing “mainly / also” text visible.
Never imply the highlight encodes personal training volume.

| Canonical key | Show this variant | Review before publication |
| --- | --- | --- |
| `bicep curl` | two dumbbells | Hand contact, elbow seam, wrist rotation and the outline at peak flexion |
| `goblet squat` | one dumbbell | Feet stay planted, weight clears knees, hip and thigh contours remain distinct |
| `romanian deadlift` | barbell | Hand spacing, knee and bar clearance, hinge and rear thigh visibility |
| `bench press` | flat bench and barbell | Bench contact, bar clearance, wrist positions and a camera that shows both hands |
| `push-up` | floor | Hands and toes stay in contact, elbows remain readable, torso clears floor |

Record the source revision, movement reviewer, review date, approved file hash and notes in
the authoring inventory. Get a trainer to check the demonstrated variant and visible motion.
A change to the motion, equipment, highlighted muscles or corresponding instructions triggers
review. Publish only approved hashes. If an exercise admits multiple setups, label the one
shown and leave the trainer's exercise notes first.

## 3. Ship one clip through the existing how-to

**Second PR · one built-in exercise behind a pilot switch.** Export the approved file to
`public/exercise-media/<id>.<content-hash>.mp4`. Generate a small manifest in
`src/data/howtos/animations.json`. The following example shows the shape. The hash is
illustrative and the byte count is from the curl prototype.

```json
{
  "format": "workout-guy/exercise-animations@1",
  "clips": {
    "bicep curl": {
      "file": "dumbbell-curl.0123456789abcdef.mp4",
      "variant": "dumbbells",
      "bytes": 80917,
      "durationMs": 3600
    }
  }
}
```

1. Add a pure resolver in `src/domain/exerciseAnimation.ts`. In
   [HowTo](../../src/ui/howto.tsx), reuse the resolved entry and the existing built-in guard.
   Reject shared entries before lookup. Read only an own property keyed by
   `libraryKey(entry.name)`. For raw names reuse `findInLibrary` or `howToKey` against
   built-ins. “dumbbell curl” resolves to “bicep curl” and “rdl” to “romanian deadlift”.
   Never use substring matches, `related`, a user-supplied URL or a name-derived path.
2. Dynamically import a small `ExerciseAnimation` component and manifest when an eligible
   how-to is open. Isolate failures from `loadBuiltInHowTos()`. Keep media out of the
   eager library and text chunk. Add the play button after “do it” in the shared renderer.
   A missing clip renders no button. Keep the existing search link and notes order.
3. Fetch video only on explicit play. Allocate the square player after the tap. Use native
   controls, `muted`, `playsInline`, `preload="none"`, `crossOrigin="anonymous"` and a label
   naming the exercise and equipment. Loop after play unless reduced motion is requested.
   Handle denied playback with a replay button. Pause on collapse, backgrounding or exercise
   change. Cancel stale requests and prevent a previous clip appearing after a swap.
4. Keep a 44px tap target, keyboard access and readable text at 390px width. A network
   failure shows “demo unavailable offline” or “couldn't load demo · retry” locally.
   Set completion, the timer and written cues must continue to work.

## 4. Make repeat playback work offline

**Third PR · cache and device tests before expanding the pilot.** Keep
[Vite's existing precache patterns](../../vite.config.ts). They include the lazy JS manifest
and text, and exclude MP4s. Avoid accidentally precaching a poster for every entry through
the existing PNG/SVG patterns. Same-origin media falls back to `default-src 'self'`.
No external media host, blob URL or CSP expansion is needed for this design.

- On the first play, check a dedicated Cache Storage cache, e.g. `exercise-clips-v1`.
  On a miss fetch the complete same-origin file without a Range header. Validate a full
  200 response, MP4 content type and expected bytes before caching. Reject HTML navigation
  fallbacks, truncated files and 206 responses. Deduplicate concurrent requests by URL.
- Use the same cache name in a narrow Workbox CacheFirst route for the hashed MP4 paths.
  Enable range handling and cacheable statuses [200]. Test that Workbox serves 206 responses
  for seeks from a cached complete file. Ordinary streamed playback can return only part of
  the file. See [Workbox media guidance](https://developer.chrome.com/docs/workbox/serving-cached-audio-and-video).
  Verify the generated worker includes the route and range plugin in the installed plugin
  version. Ensure the initial full fetch and playback do not transfer the clip twice.
- When service-worker control or storage is unavailable, play directly online and skip the
  offline promise. Handle quota failures without touching workout records or shell caches.
  Label a clip saved only after checking the complete cached response.
- Start with a 40-clip limit and a 12 MB ceiling, whichever comes first. Evict least recently
  played unpinned clips. Keep metadata local. Expire obsolete hashes after the replacement
  app has activated and old clients no longer need them. Keep the previous release's files
  reachable during the app's prompt-to-reload window.
- Only after measuring actual sizes, offer a separate optional common-exercise download with
  exact bytes, progress, cancellation, retry and removal. Account for shared hashes once.
  Browser storage may be evicted. Always preserve first-install offline text coverage.

## 5. Verify and expand

| Check | Acceptance criteria |
| --- | --- |
| Domain and data | Each key is canonical, filename is a safe hashed basename, file exists, hash and bytes agree, and approved regions belong to the exercise. Alias, related, free-text, shared and missing cases have tests. |
| Encodes | Use ffprobe for codec, dimensions, duration, frame count and absence of audio. Review the loop seam, contact points and clipping in motion. Flag clips over 300 KB for review. The largest pilot MP4 is 291,370 bytes. |
| Build | Run `pnpm typecheck`, `pnpm test` and `pnpm build`. Check Phase 27's main-chunk budget, the generated service worker and zero precached MP4 bytes. Ordinary logging and picker search fetch no media. |
| Installed PWA | Extend [howto.spec.ts](../../e2e/howto.spec.ts) on a production build. Install online, open an unseen exercise offline, then play online, close, reload offline, replay and seek. Assert text in both cases and no network requirement in the second. Repeat on physical iOS Safari and Android Chrome. |
| Failures and access | Test 404, partial response, quota failure, eviction, old worker, slow swap, reduced motion, keyboard controls, collapse and resume. Check trainer notes stay first and set logging remains one tap. |

After the curl passes, enable the other four one at a time. Then trial five harder cases
before budgeting for the curated 64. Use a Bulgarian split squat, lat pulldown, kettlebell
swing, dead bug and plank to test asymmetry, cables, momentum, alternation and holds.

Track authoring, corrections, trainer review, render time and shipped bytes separately.
Report approved coverage by canonical key alongside [howto-status.ts](../../scripts/howto-status.ts).
A missing clip remains valid. An orphan, unreviewed or corrupt published asset fails CI.
Prioritize the remaining curated exercises, then templates and swaps, then the long tail.
Estimate each batch from measured new-family and variation times. The five symmetric studies
do not establish a reliable budget for all 742.
