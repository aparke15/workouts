# phase 40: animated exercise how-tos

> **Background:** Built from the [animation technical spike](phase-27-animation-spike.md) and
> [detailed implementation plan](phase-27-animation-plan.md) produced after phase 27.

## goal
Show what a built-in exercise looks like in motion without leaving the app, while keeping the
phase 27 text how-tos instant and 100% offline from first install. Each supported built-in
exercise gets a short, silent, looping H.264 MP4 illustration rendered from an original Blender
figure wrapped in the app's own SVG muscle contours (`src/ui/bodyPaths.ts`), loaded only on
explicit tap ("play demo") and cached on-device for repeat offline playback.

> **owner decision (non-goal).** `workouts-plan.md` lists "exercise videos" under non-goals.
> Phase 27 ships text-only how-tos plus an outbound demo search link. Before moving phase 40 into
> "next", record a narrow exception for short, silent, original movement illustrations of built-in
> catalog exercises (no user uploads, no third-party embeds, no streaming API).

## scope
in:
- preserve and refine the original Blender + Python authoring pipeline under
  `tools/exercise-animation/` (authoring-only, never part of `pnpm build`), exporting muscle
  contours directly from `src/ui/bodyPaths.ts` / `scripts/body-art.ts` as structured JSON.
- pilot visual style: faceless charcoal figure with fine gray muscle-map contours and default
  theme lime-green highlights on the working regions (`mainMuscles(entry)`, plus reviewed
  supporting regions where helpful), 480×480 square, silent 20–24 fps H.264 MP4 (`yuv420p`,
  `+faststart`), ~3.6 s loop.
- self-hosted hashed MP4 assets under `public/exercise-media/<id>.<content-hash>.mp4` plus a
  lazily imported manifest `src/data/howtos/animations.json` keyed by canonical `libraryKey(name)`.
- pure resolver `src/domain/exerciseAnimation.ts`: canonical name + alias resolution against
  built-ins only (shared library entries, `related` names, and free-text names never resolve to a
  clip).
- opt-in playback inside the existing `HowTo` renderer (`src/ui/howto.tsx`): a "play demo" button
  after "do it"; fetches video only on tap; native `<video>` controls (`muted`, `playsInline`,
  `preload="none"`, `crossOrigin="anonymous"`); pauses on collapse, backgrounding, or swap;
  respects `prefers-reduced-motion`.
- offline repeat playback via dedicated Cache Storage (`exercise-clips-v1`) + narrow Workbox
  `CacheFirst` route with range-request support (`200` complete-response validation, 40-clip /
  12 MB LRU ceiling), never precaching MP4s at install.
- phased rollout: perfect `bicep curl` (dumbbells) first, then the remaining four prototype
  studies (`goblet squat`, `romanian deadlift`, `bench press`, `push-up`), then five harder
  mechanics tests (`bulgarian split squat`, `lat pulldown`, `kettlebell swing`, `dead bug`,
  `plank`), then the curated 64, then templates/swaps and the rest of the 742 catalog.
- trainer review inventory (source revision, reviewer, date, approved file hash) and CI checks
  for canonical keys, file existence, hash/byte agreement, and zero precached MP4s.

out (non-goals):
- third-party video embeds, commercial streaming APIs, or unlicensed scraped GIFs/videos.
- user-uploaded or shared-library animations (shared entries stay text-only; lifter form checks
  are phase 38).
- browser-side 3D engines (Three.js), WASM animation runtimes (Rive), or runtime AI generation.
- automatic precaching of all MP4s on app install (would add ~146 MB at ~197 KB mean across 742
  exercises).
- any new synced record kind, Dexie schema change, or account data.

## user stories
- as a lifter in the logger, opening "how to" shows the written instructions immediately; tapping
  "play demo · dumbbells" plays a clean, silent looping animation in place without shifting or
  slowing down set logging.
- as a lifter returning to the same exercise later in a basement gym with no signal, the demo I
  already played replays and seeks offline from local cache.
- as a lifter offline on an exercise I've never played before, the text how-to still loads cleanly
  and the demo area says "demo unavailable offline" without breaking anything.
- as a lifter with reduced motion enabled, the clip does not auto-loop unexpectedly.
- as a trainer, my exercise notes still appear first above the generic how-to and its demo.

## ux
All at 390px, thumb zone, theme tokens, no hover dependency.
- **Entry point (`src/ui/howto.tsx`)**: inside `HowTo`, placed right after the "do it" steps
  section, a full-width button (`min-h-11`): `▶ play demo` (or `▶ play demo · <variant>` when an
  exercise supports multiple setups, e.g. `▶ play demo · dumbbells`). Absent when no approved clip
  exists for the canonical built-in entry.
- **On tap**: allocates a square container (`aspect-square`, dark self-contained illustration
  panel legible across all 26 app themes) and loads `<video controls muted playsInline preload="none" crossOrigin="anonymous">`.
- **Loop & reduced motion**: loops after play unless `prefers-reduced-motion: reduce` is active;
  if autoplay after tap is blocked, shows a clear replay control.
- **Lifecycle**: pauses immediately when the disclosure collapses, the sheet closes, the tab
  backgrounds, or the exercise changes/swaps; cancels stale fetch/load promises so an old clip
  never flashes onto a new exercise.
- **Errors**: network/offline failure renders `"demo unavailable offline"` or
  `"couldn't load demo · retry"` locally inside the demo slot; text instructions, set logging,
  and timers are unaffected.
- **Search link**: keep the phase 27 `"search for a demo ↗"` link available throughout the pilot.

## data model & caching
No synced records, no Dexie tables, no migrations.

`src/data/howtos/animations.json` (new, lazily imported only when an eligible built-in how-to is opened):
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

`src/domain/exerciseAnimation.ts` (new, pure):
- Resolves only built-in entries (`!('status' in entry)`) via own-property lookup on
  `libraryKey(entry.name)`.
- Rejects shared entries, `related` matches, path traversal, or non-hashed filenames.
- Validates manifest format, safe basename (`^[a-z0-9-]+\.[a-f0-9]{16}\.mp4$`), positive `bytes`
  and `durationMs`.

**Offline caching (`vite.config.ts` + `src/ui/exerciseAnimation.tsx`)**:
- Keep `workbox.globPatterns` excluding `.mp4` so install size stays flat (avoid adding per-clip
  `.png`/`.svg` posters that would accidentally match existing glob patterns).
- Dedicated Cache Storage cache `exercise-clips-v1`: on first play, fetch the full same-origin
  MP4 without a `Range` header, verify HTTP `200`, `video/mp4` content type, and expected byte
  count before writing to cache; deduplicate concurrent fetches by URL.
- Narrow Workbox `CacheFirst` runtime route for `/exercise-media/*.mp4` using the same cache name
  with Workbox `RangeRequestsPlugin` and `cacheableResponse: { statuses: [200] }` so Safari/Chrome
  byte-range seeks work cleanly offline.
- Enforce a local 40-clip / 12 MB LRU ceiling (whichever comes first), retiring obsolete hashes
  only after a replacement service worker activates. Never touch workout data or shell caches on
  quota failure.
- Same-origin delivery fits existing `default-src 'self'` CSP (optionally make `media-src 'self'`
  explicit in `vite.config.ts`).

## edge cases
- Alias lookup ("dumbbell curl" → `bicep curl`, "rdl" → `romanian deadlift`): resolves to the
  canonical clip; `related` ("seated calf raise" → `calf raise`) does not.
- Shared library entry or free-text exercise: no play button, no manifest fetch.
- Service worker unavailable or Cache Storage quota exceeded: falls back to online playback
  without promising offline availability or failing the page.
- HTML SPA fallback or `206` partial response: rejected before entering `exercise-clips-v1`.
- Rapid exercise switching (superset strip / quick swap): stale load aborted; previous clip
  cannot appear under the new exercise.
- App update while an old client waits on the reload toast: retain previous release's hashed MP4s
  during the prompt-to-reload window.

## tests
unit (vitest):
- `exerciseAnimation.test.ts`: canonical/alias lookup, rejects shared/related/free-text, rejects
  unsafe filenames, verifies every manifest entry's file exists on disk and matches hash + byte
  length, and verifies highlighted regions belong to `LibraryEntry.muscles`.
- `howto.test.ts` / build checks: Phase 27 main-chunk budget holds, zero MP4s in Workbox precache
  manifest, generated `sw.js` includes the `exercise-clips-v1` route and range plugin.

authoring / media CI:
- `ffprobe` check on published clips: H.264 (`avc1`), `yuv420p`, 480×480, no audio stream,
  expected duration/frame count, flag clips > 300 KB for review.
- `pnpm howto-status` extended (or sibling script) to report approved animation coverage alongside
  text coverage.

e2e (playwright + physical device validation):
- Extend `e2e/howto.spec.ts` on a production build: install online, verify zero MP4 requests during
  ordinary logging and picker search; open an unseen exercise offline (text works, demo says
  unavailable); play online, collapse, reload offline, replay and seek from cache; verify 404,
  partial-response rejection, reduced motion, keyboard controls, and swap cancellation.
- Repeat offline replay and seeking on physical iOS Safari and Android Chrome before expanding past
  the first clip.

## privacy & security
- Static first-party assets served same-origin: no new personal data, no external media host, no
  third-party requests when playing a clip, no privacy policy change required.
- Strict CSP preserved (`default-src 'self'` / `media-src 'self'`); no `blob:` media or external
  origins needed.
- Authoring archive and Blender scenes kept clean of third-party unlicensed assets; only original
  and license-cleared scripts live in `tools/exercise-animation/`.

## glossary (proposed for `GLOSSARY.md`)
- **exercise demo**: a short, silent, looping illustration of a built-in catalog exercise inside its
  how-to, played on demand and cached locally after first play. *Avoid*: tutorial video, form check.

## open questions
1. **Non-goal exception**: approve narrowing `workouts-plan.md` "exercise videos" to exclude
   third-party/hosted videos while allowing original, silent, reviewed movement illustrations?
2. **Hosting at scale**: start on Cloudflare Pages same-origin for the pilot (5 → 64 clips,
   ~1–13 MB); move to same-origin Cloudflare R2 if scaling to all 742 (~146 MB) outgrows Pages
   asset limits or release retention?
3. **Optional offline pack**: after measuring real sizes on the curated 64, offer an explicit
   "download common demos (~13 MB)" setting with progress/cancel/clear, or keep strictly
   cache-on-play?
4. **Holds and stretches**: render a short setup-into-hold sequence or a static diagram for
   isometric holds (e.g. `plank`, `hollow body hold`) where looping implies unwanted motion?

## files to touch
- `tools/exercise-animation/` (new, authoring-only): Node exporter for `src/ui/bodyPaths.ts`,
  modular Blender/Python generator, review-sheet renderer, FFmpeg encoder, README & dependency pins.
- `public/exercise-media/*.mp4` (new): approved hashed MP4 clips.
- `src/data/howtos/animations.json` (new): lazy manifest of approved clips.
- `src/domain/exerciseAnimation.ts` (+ `exerciseAnimation.test.ts`): pure resolver & manifest checks.
- `src/ui/exerciseAnimation.tsx` (new): lazy player, `exercise-clips-v1` full-fetch + LRU cache.
- `src/ui/howto.tsx`: opt-in play button after "do it" for built-ins with a clip.
- `vite.config.ts`: Workbox `CacheFirst` + `RangeRequestsPlugin` route for `/exercise-media/*.mp4`
  and explicit `media-src 'self'`.
- `e2e/howto.spec.ts`: online/offline playback, range seek, failure and reduced-motion checks.

## suggested slices
1. **Authoring pipeline + refined curl**: move generator into `tools/exercise-animation/`, export
   contours cleanly from `src/ui/bodyPaths.ts`, refine hands/joints/contours on `bicep curl`, and
   document clean-checkout reproduction.
2. **Single-clip UI integration**: `animations.json`, `exerciseAnimation.ts`, lazy
   `ExerciseAnimation` player behind a pilot flag for `bicep curl`.
3. **Offline caching & device validation**: `exercise-clips-v1` full-fetch + Workbox range route,
   40-clip / 12 MB LRU eviction, Playwright + physical iOS Safari & Android Chrome offline tests.
4. **Five-study pilot → five hard-case trial**: enable the other 4 studies (`goblet squat`,
   `romanian deadlift`, `bench press`, `push-up`), then prove asymmetry, cables, momentum,
   alternation, and holds (`bulgarian split squat`, `lat pulldown`, `kettlebell swing`, `dead bug`,
   `plank`).
5. **Curated 64 → full catalog**: expand in trainer-reviewed batches (curated 64, then templates &
   swaps, then long tail), tracking authored/reviewed coverage and deciding R2 hosting + optional
   offline pack once real sizes are measured.
