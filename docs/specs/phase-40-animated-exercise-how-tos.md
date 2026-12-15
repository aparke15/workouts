# phase 40: animated exercise how-tos

> **Background:** Built from the [animation technical spike](phase-27-animation-spike.md) and
> [detailed implementation plan](phase-27-animation-plan.md) produced after phase 27. Those
> documents record the pre-rendered MP4 direction. Slices 1–3 shipped it in #112.
>
> **Architecture pivot (13 December 2026).** A follow-up prototype replaced per-exercise video
> with one **shared, quantized, skinned rig** rendered on demand in WebGL. Each exercise
> contributes only a ~1.3–1.8 kB deflate-compressed **skeletal track**. Phase 40 now targets
> this **Shared-Rig WebGL 360°** architecture. The MP4 pipeline remains as the fallback path.
> See [measured prototype results](#measured-prototype-results) and
> [architectural constraints](#architectural-constraints).

## goal
Show what a built-in exercise looks like in motion without leaving the app, from any angle,
while keeping the phase 27 text how-tos instant and 100% offline from first install. Each
supported built-in exercise gets a silent, looping 3D demo: an original faceless mannequin
wearing the app's own muscle contours (`src/ui/bodyPaths.ts`) that the lifter can orbit 360°.
It is loaded only on explicit tap ("play demo") and cached on-device for repeat offline playback.
The whole 742-exercise catalog is projected to cost about as much as ten MP4 clips.

> **owner decision (non-goal).** `workouts-plan.md` lists "exercise videos" under non-goals.
> Phase 27 ships text-only how-tos plus an outbound demo search link. Before moving phase 40 into
> "next", record a narrow exception for short, silent, original movement illustrations of built-in
> catalog exercises (no user uploads, no third-party embeds, no streaming API). The exception
> covers both the 3D demo and its MP4 fallback.

## measured prototype results
Measured on the `feat/phase-40-webgl-360-*` prototype (commit "Prototype on-demand 360°
exercise demos with a shared quantized rig") for `bicep curl` and `romanian deadlift`. Sizes are
gzip in decimal kB, as Node's `zlib.gzipSync` reports them (the budget tests use the same call).

| Asset | Prototype (LBS) | Current (DQS) | Loaded |
| --- | ---: | ---: | --- |
| Main entry chunk delta | **−7 B** gzip | ≈ 0 (201.68 kB total) | always (no regression) |
| Three.js viewer chunk (`exerciseViewer-*.js`) | **155.6 kB** gzip | 157.3 kB | once, on first play |
| `fflate` inflate (shared chunk, already a dependency) | **2.8 kB** gzip | unchanged | once, on first play |
| Mannequin `.glb` | **111.6 kB** gzip, 8,968 tris | 121.6 kB, 9,724 tris | once, on first play |
| Equipment `.glb` (dumbbell + barbell together) | **29.7 kB** gzip | unchanged | once per prop |
| Skeletal track per exercise (72 samples, 3.6 s) | **1.29–1.75 kB** gzip | unchanged | per exercise |
| Track export time | **~20 ms** per track | unchanged | authoring only |

The "current" column follows the joint-volume follow-up ("Preserve joint volume in the shared
WebGL rig…"). It adds dual-quaternion skinning to the Three.js viewer as a ~0.5 kB shader
patch (`src/ui/exerciseSkinning.ts`). The exporter splits long edges across the elbow bend and
blends shoulder weights across the arm and trunk charts. That raises the mannequin to
9,724 triangles / 5,326 vertices. The lat pulldown follow-up adds two shoulder joints
and upper-back weights (190,572 B raw) and updates the pulldown seat and track.

- **Per-exercise marginal cost** is the track alone: 1.29 kB (curl) and 1.75 kB (RDL), against
  70.5 kB and 153.0 kB for the same exercises as MP4. Tracks are already DEFLATE-compressed, so
  transfer gzip barely changes them.
- **Projected full catalog:** 742 tracks (~1.0–1.3 MB) plus the mannequin and a shared prop
  library come to **~1.5–2 MB** in total, against ~146 MB for 742 MP4s. This fits same-origin
  **Cloudflare Pages** and the existing **12 MB** on-device demo cache ceiling. No R2 bucket,
  object-storage origin or CSP expansion is needed.
- **First-play cost** is ~300 kB gzip (viewer 157 + `fflate` 3 + mannequin 121 + one prop
  13–17 + one track ~1.5). After that, each new exercise costs ~1.5 kB plus any prop not yet
  seen.
- The prototype figures came from the original build. Rebuilding the same code on the rebased
  branch under Vite 8.4 gave 156.8 kB for the viewer. Treat ±1–2 kB as build-to-build noise.
  Budgets are enforced in tests, not by quoting these figures.
- Budgets enforced by `src/domain/exerciseRig.test.ts`: mannequin ≤ 150 kB gzip and
  6,000–10,000 triangles, all props together ≤ 90 kB gzip, each track ≤ 15 kB raw, content
  hashes match filenames, on-disk bytes match `rig.json`, `KHR_mesh_quantization` is the only
  required extension, and every track joint and attachment exists in the rig. The DQS shader's
  inputs are also checked: one or two ordered influences per vertex summing to 255, and a
  uniform 2× scale in every inverse bind.

## architectural constraints
These are hard requirements. A change that violates one needs its own spec revision.

### 1. strict CSP: no WASM, no decoder workers, no `blob:` workers
The production CSP (`vite.config.ts`, `securityHeaders`) stays exactly as it is:
`script-src 'self'` with no `'wasm-unsafe-eval'`, and `worker-src 'self'`.
- **Zero WASM.** No Draco, no Meshopt/`EXT_meshopt_compression`, no Basis/KTX2 transcoders, no
  Rive or other WASM animation runtime. Geometry compression comes only from
  `KHR_mesh_quantization` (signed-normalized shorts for positions and UVs, bytes for normals and
  weights). It decodes on the GPU with no CPU-side decoder.
- **Zero `blob:` workers.** Decoding happens synchronously on the main thread: GLB parsing via
  `GLTFLoader.parseAsync` and track inflate via `fflate.unzlibSync` (~1–2 kB per track). No
  loader may spawn a worker from a `blob:` or `data:` URL.
- **No embedded textures.** GLBs carry a single embedded buffer with no `uri` and no images.
  The skin texture is generated at runtime (see 3), so `img-src blob:` is never exercised for
  demos.
- **Same-origin only.** Every byte (viewer chunk, GLBs, tracks, MP4 fallback) is served from
  `/assets/` or `/exercise-media/` on the app's origin.
- CI must assert this (to be added in slice 4). The viewer chunk must contain no `WebAssembly`
  reference and no `new Worker`, and no published GLB may list any `extensionsUsed` entry other
  than `KHR_mesh_quantization`. The current production build was checked by hand and passes.

### 2. engine-agnostic rig and track format
Three.js is the *current* viewer, not the format. Assets are written so a different runtime can
consume them unchanged.
- **Rig** (`mannequin.<hash>.glb`): core glTF 2.0 + `KHR_mesh_quantization`, one skinned mesh
  named `Athlete`, 17 named joints (`pelvis`, `spine`, `head`, `scapula±1`, `arm±1`, `forearm±1`, `hand±1`,
  `thigh±1`, `shin±1`, `foot±1`). Joint rest axes align with model axes. Quantization scale
  (2 m per unit) is folded into the inverse bind matrices as a uniform 2× scale plus
  translation, so no viewer-specific dequantization is needed. **At most two joint influences
  per vertex, strongest first**, so any runtime can blend a single adjacent bone pair (this is
  what makes DQS cheap). The mesh transform stays at identity, and only rigid joint rotations
  plus pelvis translation are animated (no joint scale). Rigid hands and shoes are part of the
  mesh. The exporter, the shader and the asset tests change together if any of these change.
  Each scapula sits between the spine and its arm. Tracks without scapula rotations keep
  the original shoulder positions and arm rotations. The v2 track format is unchanged.
- **Props** (`<prop>.<hash>.glb`): unskinned, vertex-colored and scaled through the node
  transform. Hand-held props (`dumbbell`, `barbell`, `kettlebell`, `lat-bar`) are centered at the
  grip or bar midpoint; scene props (`bench`, `pulldown-seat`) are centered on the floor under
  their middle. Props are shared across demos.
- **Track** (`<exercise>.<hash>.track`), format version 2: UTF-8 JSON compressed with zlib
  DEFLATE. Fields: `version`, `durationMs`, optional `loop: false`, `view` (`[x, y, z, half]`:
  orbit centre and orthographic half-size covering every sampled pose and prop), `muscles`
  (body-map muscle groups to highlight), `attachments` (`{ prop, joint?, offset, rotation? }`:
  joint-local placement when `joint` is set, otherwise a static scene prop in model space;
  `rotation` is xyzw and omitted at identity), `root` (pelvis translation deltas in 0.1 mm
  units) and `rotations` (joint name → local xyzw quaternions scaled by 32767, hemisphere-
  continuous). Samples are 50 ms apart. A looping track wraps to sample zero
  (`durationMs = samples × 50`); a `loop: false` track plays once and holds its last sample
  (`durationMs = (samples − 1) × 50`). Omitted joints stay at rest. glTF axes throughout. The
  track names no Three.js type, so any skinning runtime can consume it. The viewer still reads
  version 1 (`{ joint, offset }` attachments of the demo's only prop, default framing) for one
  release.
- **Manifest** (`src/data/howtos/rig.json`): `mannequin` + `mannequinBytes`, a shared
  `props[name] = { file, bytes }` table, plus
  `demos[libraryKey] = { variant?, props: [name…], track, trackBytes }` (on-disk byte counts
  written by the exporter, enabling exact "save offline" sizes). Bodyweight demos list no props.
  It is keyed and resolved exactly like `animations.json`: built-ins only, own-property lookup,
  safe hashed basenames.
- **Skinning.** The viewer uses **dual-quaternion skinning** to preserve volume at elbows,
  shoulders and hips. Today this is a patch of the Three.js `MeshStandardMaterial` vertex shader
  (`src/ui/exerciseSkinning.ts`): once per draw it converts the 17 bone matrices to a 34-`vec4`
  dual-quaternion palette and blends the two influences per vertex, aligned to the same
  hemisphere. Linear blend skinning is kept only as a reference for comparison.
- **Future viewer swap.** Because rig and tracks are engine-agnostic, the ~157 kB Three.js chunk
  can later be replaced by a purpose-built **~8–14 kB WebGL2 DQS viewer** (GLB subset parser,
  the same DQS vertex shader, one prop shader, orthographic camera, Canvas2D atlas). The DQS
  maths already exists, so the swap is now motivated by first-play bytes, not deformation
  quality. It would need no change to any published asset or manifest. Any format change bumps
  `version` and keeps the reader backward-compatible for one release.

### 3. live body-map theming via Canvas2D UV atlas
- The skin texture is **painted at runtime** by `paintAtlas` (`src/ui/exerciseTexture.ts`) into a
  768 × 2304 canvas (trunk, arm and leg charts). It samples the quadratic paths in
  `src/ui/bodyPaths.ts` `SHAPES` and projects them through the same cylindrical UV unwrap the
  Blender exporter uses. There is one source of truth for muscle outlines: the body map.
- Colors come from live CSS tokens (`--accent`/`--color-hit` for highlighted muscles,
  `--color-line`, `--color-faint`, `--color-raised`, `--color-panel`). A `MutationObserver` on
  `data-theme`, `data-scheme` and `style` repaints the atlas, so all 26 themes and light/dark
  schemes work with **zero per-theme assets**. This replaces the MP4 pilot's single dark panel.
- Highlighted regions come from the track's `muscles`. They must be a subset of the entry's
  `mainMuscles(entry)`, or a reviewed supporting region from `entry.muscles`. A highlight means
  "notice this muscle", never measured activation or the lifter's training volume.
- Editing `scripts/body-art.ts` / `bodyPaths.ts` changes the 3D demo automatically. A
  screenshot check guards the atlas fit at the trunk/leg chart join.

### 4. 360° interaction that never fights the scroll
- The canvas uses `touch-action: pan-y` (`touch-pan-y`). Vertical swipes scroll the how-to
  sheet natively. Only **horizontal** drags orbit the camera, after a 5 px dead zone and with
  pointer capture. One full canvas width equals one full turn.
- **Angle snap pills** (`front`, `3/4`, `side`, `back`, each a 44 px target, `aria-pressed`)
  animate the yaw along the shortest arc. Dragging clears the active pill. The default view is `3/4`.
- Fixed camera elevation and an orthographic frustum keep head, feet and both bar ends in frame
  at every angle. Yaw is the only free axis (no pitch, no zoom) in this phase.
- Play/pause button plus a `demo position` range scrubber. Seeking pauses.
- `prefers-reduced-motion: reduce` starts paused at 25% of the cycle, snaps angle changes
  instantly, and pauses if the preference flips mid-play.
- Rendering runs only while the canvas intersects the viewport and the document is visible
  (`IntersectionObserver` + `visibilitychange`). It idles completely when paused and settled.

### 5. MP4 fallback path
The phase 40 Slices 1–3 MP4 pipeline (`animations.json`, `exercise-clips-v1`, range-request
route) stays in place as the fallback, not as a parallel product.
- The 3D demo is chosen when `rig.json` has the canonical key. Otherwise, if
  `animations.json` has a clip, the MP4 player is used. Otherwise no button is shown.
- A failed 3D load (no WebGL/WebGL2, context creation failure, invalid asset, non-200) shows
  `couldn't load 3D demo · retry · use video`. "use video" switches that how-to to the MP4 clip
  for the session.
- MP4s are rendered from the **same** Blender scene and motion curves as the track, so the two
  paths cannot drift. Whether every exercise keeps an MP4 at full-catalog scale is an open
  question (see below). The 3D path must never *depend* on the MP4 existing.

### 6. device validation gates (must pass before scaling)
The prototype was validated in mobile Chromium emulation only. Two gates block expansion.

**Gate A: before the 10-exercise trial (and before any default-on rollout):**
- **iOS Safari WebGL context lifecycle** on a physical iPhone, both installed PWA and in-browser.
  Cover background → foreground, lock → unlock, app switch, long sustained playback (≥ 5 min,
  thermal), opening and closing the sheet repeatedly (≥ 20 mount/unmount cycles with no leaked
  contexts; `forceContextLoss` on unmount), and a forced `webglcontextlost` →
  `webglcontextrestored` that shows "restoring demo…" and resumes with the texture repainted.
  Also check that scrolling the sheet over the canvas stays smooth.
- **Joint skinning quality: DQS vs LBS.** DQS is implemented, and the e2e run checks it in
  emulation (no shader errors; peak curl flexion and deepest RDL hinge at 50% of the cycle, front,
  3/4, side and back, in both themes). On physical iPhone (Apple GPU) and Android, confirm the
  patched shader compiles and that the curl at full elbow flexion and the RDL at the deepest
  hinge match the Blender reference. Look for candy-wrapper collapse, volume loss or bulging at
  elbows, shoulders and hips, and compare once against LBS to record the improvement. Record a
  pass, or a "fix with extra joints / corrective weights in the exporter" verdict.
- Physical Android Chrome: the same lifecycle and offline replay checks.

**Gate B: before the curated 64, and again before all 742:**
- Gate A still passes on the current iOS release.
- The skinning verdict holds across the ten trial movements (asymmetry, cables, momentum,
  alternation, holds). If DQS with two influences fails on any, fix it in the shared rig
  (extra joints, corrective weights, edge splits) before scaling. Do not author around
  artefacts per exercise.
- Measured bytes per track stay within the 15 kB budget, and the projected catalog total stays
  under the 12 MB cache ceiling.

## scope
in:
- Blender + Python authoring pipeline under `tools/exercise-animation/` (authoring-only, never
  part of `pnpm build`). It now exports both the shared rig/props/tracks (`export_webgl.py`) and
  the MP4 fallback from the same scene and motion curves.
- Visual style: faceless mannequin with live body-map contours and theme-accent highlights on the
  working regions, orbitable 360°, ~3.6 s loop at 20 fps sampling.
- Content-hashed assets under `public/exercise-media/` (`*.glb`, `*.track`, fallback `*.mp4`),
  with lazily imported manifests `src/data/howtos/rig.json` and `src/data/howtos/animations.json`
  keyed by canonical `libraryKey(name)`.
- Pure resolver `src/domain/exerciseAnimation.ts`: canonical name + alias resolution against
  built-ins only (shared library entries, `related` names and free-text names never resolve).
- Opt-in playback inside the existing `HowTo` renderer (`src/ui/howto.tsx`) via a lazy
  `exerciseAnimation` chunk. The Three.js viewer is a second lazy chunk, imported only on tap.
- Offline repeat playback via the `exercise-3d-v1` Cache Storage cache (viewer chunk, GLBs,
  tracks; Workbox `CacheFirst`, `ignoreVary`, `[200]` only). The viewer chunk is excluded from
  precache. The MP4 fallback keeps `exercise-clips-v1` with range support. Nothing demo-related is
  precached at install.
- Phased rollout gated by the device validation gates above.
- Trainer review inventory (source revision, reviewer, date, approved hashes for the track *and*
  its MP4) and CI checks for canonical keys, file existence, hashes, budgets and CSP constraints.

out (non-goals):
- third-party video embeds, commercial streaming APIs, or unlicensed scraped GIFs/videos/mocap.
- user-uploaded or shared-library animations (shared entries stay text-only; lifter form checks
  are phase 38).
- WASM runtimes or decoders (Rive, Draco, Meshopt, Basis), `blob:` workers, and runtime AI
  generation.
- free camera (pitch/zoom), physics, IK in the browser, or per-user motion edits.
- automatic precaching of any demo asset on install.
- any new synced record kind, Dexie schema change, or account data.

## user stories
- as a lifter in the logger, opening "how to" shows the written instructions immediately; tapping
  "play demo · dumbbells" shows the movement in place, and I can swipe sideways or tap "side" to
  see the hinge or elbow path without shifting or slowing down set logging.
- as a lifter scrolling the how-to sheet, a vertical swipe over the demo scrolls the sheet; it
  doesn't spin the figure.
- as a lifter returning to the same exercise later in a basement gym with no signal, the demo I
  already played replays offline and says "saved offline". A *new* exercise that shares the
  rig only needs its ~1.5 kB track, which I can't fetch offline, so it says "demo unavailable
  offline".
- as a lifter on a theme other than the default, the figure's highlights use my theme's accent.
- as a lifter whose phone can't run the 3D demo, I can tap "use video" and still see the movement.
- as a lifter with reduced motion enabled, the demo starts paused and doesn't spin between angles.
- as a trainer, my exercise notes still appear first above the generic how-to and its demo.

## ux
All at 390px, thumb zone, theme tokens, no hover dependency.
- **Entry point (`src/ui/howto.tsx`)**: after the "do it" steps, a full-width button (`min-h-11`):
  `▶ play demo` / `▶ play demo · <variant>`, with a trailing `saved offline` hint once the viewer
  chunk and all three assets are cached. Absent when neither manifest has the canonical key.
- **On tap**: `loading demo…` status, then a square canvas (`aspect-square`) on a `bg-base` panel.
  Below it are the play/pause button + scrubber row and the angle pill row. A caption reads
  `drag to rotate · <highlighted muscles>` in the theme's hit color, plus `shown with <variant>`.
- **Lifecycle**: the render loop stops when off-screen, backgrounded or paused. The canvas, GL
  context, geometry and texture are disposed on collapse/close/swap, and stale loads are aborted
  so a previous exercise never appears under a new one. On context loss, an overlay reads
  `restoring demo…` until restore.
- **Errors**: `demo unavailable offline`, or `couldn't load 3D demo` with `retry` and `use video`,
  all inside the demo slot. Text, set logging and timers are unaffected.
- **Search link**: keep the phase 27 `"search for a demo ↗"` link throughout the rollout.

## data model & caching
No synced records, no Dexie tables, no migrations.

`src/data/howtos/rig.json` (lazy, bundled into the `exerciseAnimation` chunk), abridged:
```json
{
  "mannequin": "mannequin.2b97a750f7b7e72d.glb",
  "mannequinBytes": 190572,
  "props": {
    "dumbbell": { "file": "dumbbell.2e9d895aacc7db02.glb", "bytes": 26604 },
    "bench": { "file": "bench.923b4dcaea465ec1.glb", "bytes": 5444 }
  },
  "demos": {
    "bicep curl": {
      "variant": "dumbbells", "props": ["dumbbell"],
      "track": "bicep-curl.337e2ed5f1c27511.track", "trackBytes": 1382
    },
    "bulgarian split squat": {
      "variant": "dumbbells", "props": ["bench", "dumbbell"],
      "track": "bulgarian-split-squat.73460c88891ac3f0.track", "trackBytes": 5477
    },
    "plank": { "props": [], "track": "plank.be8480135b2c5425.track", "trackBytes": 2805 }
  }
}
```
`src/data/howtos/animations.json` (MP4 fallback) keeps its Slice 2 shape
(`workout-guy/exercise-animations@1`, `{ file, variant, bytes, durationMs }`). For a key in both
manifests, the clip's `durationMs` must equal the track's, and both must show the same equipment
variant.

**Offline caching (`vite.config.ts` + `src/ui/exerciseAnimation.tsx`)**:
- `globIgnores` excludes `**/exerciseViewer-*.js`, so install size stays flat. `globPatterns`
  never match `.glb`, `.track` or `.mp4`.
- `exercise-3d-v1`: Workbox `CacheFirst` for `/exercise-media/<name>.<hash16>.(glb|track)` and
  `/assets/exerciseViewer-*.js` (same-origin, `ignoreVary`, statuses `[200]`). On first play the
  page also writes the responses and the viewer URL itself, so an uncontrolled first page still
  works offline after reload. A marker entry records which viewer build is cached, so the
  "saved offline" hint is only shown when this build's renderer is present.
- Quota/private-mode failures fall back to online playback without the offline promise, and never
  touch workout data or shell caches.
- **Size discipline:** the shared rig makes the 3D cache small (~0.3 MB for the first exercise,
  ~1.5 kB per further exercise). The 40-clip / 12 MB LRU ceiling stays on `exercise-clips-v1`
  (MP4). For `exercise-3d-v1`, obsolete hashes (old mannequin, props, tracks, viewer builds) are
  removed after a new service worker activates, retaining the previous release's files during the
  prompt-to-reload window.
- No CSP change is needed: `connect-src 'self'` covers `fetch`, `script-src 'self'` covers the
  lazy viewer chunk, and `media-src 'self'` covers the MP4 fallback.

## edge cases
- Alias lookup ("dumbbell curl" → `bicep curl`, "rdl" → `romanian deadlift`) resolves to the
  canonical demo; `related` ("seated calf raise" → `calf raise`) does not.
- Shared library entry or free-text exercise: no play button, no manifest fetch.
- WebGL unavailable, blocked or out of contexts: `use video` fallback when an MP4 exists,
  otherwise text only.
- iOS reclaims the GL context in the background: on `webglcontextlost`, call `preventDefault`,
  stop the loop and show the overlay. On restore, rebuild GPU resources and repaint the atlas.
- Theme or scheme change while playing: the atlas repaints within one frame and the pose is
  unaffected.
- Mixed-version caches (new manifest, old viewer, or the reverse): content hashes make each file
  immutable. A missing piece offline reads as "demo unavailable offline", never a broken render.
- Rapid exercise switching (superset strip / quick swap): the in-flight load is aborted and the
  previous figure is disposed before the next mounts.
- Holds and isometrics (`plank`, `hollow body hold`): the track may be a short setup into a
  static pose. The scrubber still works and nothing loops misleadingly.

## tests
unit (vitest):
- `exerciseAnimation.test.ts` (from Slice 2): canonical/alias lookup, rejects shared/related/
  free-text, unsafe filenames; MP4 manifest file/hash/byte agreement.
- `exerciseRig.test.ts`: GLB header/length, single embedded buffer, `KHR_mesh_quantization` only,
  triangle and gzip budgets, hash = filename. Track: version, `durationMs` matches the MP4
  manifest, expected highlighted muscles and attachment counts, attachments and rotation joints exist in the rig, sample
  counts agree, quaternions normalized at 32767.
- Add: `rig.json` keys ⊆ built-in canonical keys; `muscles` ⊆ `entry.muscles`; every key with a
  3D demo also resolves through the same alias rules; budget for the total catalog projection.
- Add build checks: main-chunk budget holds, the viewer chunk is not precached, it contains no
  `WebAssembly`/`new Worker`, and generated `sw.js` contains the `exercise-3d-v1` route.

authoring CI:
- `export_webgl.py` is deterministic: re-export from a clean checkout yields identical hashes.
- MP4 fallback `ffprobe` checks are unchanged (H.264, `yuv420p`, 480×480, no audio).
- `pnpm howto-status` (or a sibling) reports 3D and MP4 coverage per canonical key.

e2e (playwright, production build) + physical devices:
- `e2e/howto.spec.ts`: zero demo requests during logging and picker search; first play online,
  reload offline, replay from `exercise-3d-v1`; unseen exercise offline says unavailable; forced
  context loss/restore; angle pills and horizontal drag change the view while vertical swipe
  scrolls; reduced motion; `use video` fallback; swap cancellation. Screenshots per theme scheme
  at 50% of the cycle (peak curl flexion, deepest RDL hinge) from all four angles, with zero
  shader/`WebGLProgram` console errors.
- Gate A / Gate B device runs on physical iOS Safari and Android Chrome, recorded in the review
  inventory.

## privacy & security
- Static first-party assets served same-origin: no new personal data, no external media host, no
  third-party requests during playback, no privacy policy change required.
- CSP unchanged and strict (see constraint 1): no `'wasm-unsafe-eval'`, no `blob:` workers, no
  new origins. `three` is a pinned npm dependency bundled at build time, never loaded from a CDN.
- Assets are parsed from same-origin, content-hashed files only. Manifests never accept
  user-supplied URLs or name-derived paths.
- Authoring sources contain only original and license-cleared scripts and geometry.

## glossary (proposed for `GLOSSARY.md`)
- **exercise demo**: a short, silent, looping illustration of a built-in catalog exercise inside
  its how-to, played on demand and cached locally after first play. *Avoid*: tutorial video,
  form check.
- **shared rig**: the single quantized, skinned mannequin (plus prop library) that every exercise
  demo animates. *Avoid*: model, avatar.
- **motion track**: the per-exercise, deflate-compressed skeletal animation (joint rotations, root
  motion, prop attachments, highlighted muscles) applied to the shared rig. *Avoid*: clip (an MP4
  fallback is a clip).

## open questions
1. **Non-goal exception**: approve narrowing `workouts-plan.md` "exercise videos" to exclude
   third-party/hosted videos while allowing original, silent, reviewed movement illustrations (3D
   and MP4 fallback)?
2. **MP4 fallback coverage at scale**: keep an MP4 for every exercise (~146 MB on Pages at
   742), only for the curated 64 (~13 MB), or drop MP4 once Gate B passes and fall back to text
   only? This is the only thing that could reintroduce an R2 question.
3. **Custom viewer timing**: DQS already ships as a Three.js shader patch, so the custom
   ~8–14 kB WebGL2 DQS viewer is purely a byte win. Do it only if first-play size or Three.js
   upgrade churn becomes a problem, or proactively before the curated 64 to recover ~145 kB of
   first-play bytes?
4. **Optional offline pack**: with the whole catalog at ~1.5–2 MB, offer "save all demos offline"
   (one tap, exact bytes, removable) instead of cache-on-play?
5. **Holds and stretches**: setup-into-hold tracks vs a static posed rig for isometrics?

## files to touch
- `tools/exercise-animation/` (Slice 1, extended): `export_webgl.py` rig/prop/track exporter,
  shared figure/equipment modules, MP4 render + encode, README.
- `public/exercise-media/` : hashed `mannequin.*.glb`, `<prop>.*.glb`, `<exercise>.*.track`,
  fallback `<exercise>.*.mp4`.
- `src/data/howtos/rig.json` (new) and `src/data/howtos/animations.json` (Slice 2).
- `src/domain/exerciseAnimation.ts` (+ test) and `src/domain/exerciseRig.test.ts`.
- `src/ui/exerciseAnimation.tsx`: lazy entry, 3D-first selection, `exercise-3d-v1` caching, MP4
  fallback player.
- `src/ui/exerciseViewer.tsx` (new, lazy): Three.js scene, track sampling, orbit, snap pills,
  lifecycle and context-loss handling.
- `src/ui/exerciseTexture.ts` (new): Canvas2D atlas painter from `bodyPaths.ts`.
- `src/ui/exerciseSkinning.ts` (new): dual-quaternion skinning shader patch + per-draw palette.
- `src/ui/howto.tsx`: `lazy` + `Suspense` demo slot after "do it" for built-ins.
- `vite.config.ts`: `exercise-3d-v1` runtime route, viewer chunk precache exclusion; CSP untouched.
- `e2e/howto.spec.ts`: offline replay, context recovery, orbit vs scroll, fallback, screenshots.

## suggested slices
1. ✅ **Authoring pipeline + refined curl** (#112): generator in `tools/exercise-animation/`,
   contours exported from `src/ui/bodyPaths.ts`, reproducible from a clean checkout.
2. ✅ **Single-clip UI integration** (#112): `animations.json`, `exerciseAnimation.ts`, lazy MP4
   player for `bicep curl` and `romanian deadlift`.
3. ✅ **MP4 offline caching** (#112): `exercise-clips-v1` full-fetch + Workbox range route,
   40-clip / 12 MB LRU. This is now the fallback path.
4. **Shared-rig WebGL 360° prototype → production** (this branch): `export_webgl.py`, quantized
   mannequin + props, v1 tracks, `rig.json`, lazy Three.js viewer with live atlas theming,
   `touch-action: pan-y` orbit + angle pills, `exercise-3d-v1` caching, `use video` fallback,
   and ✅ dual-quaternion skinning with elbow/shoulder weight refinement. Harden with the added unit/build checks (CSP, precache exclusion, manifest/muscle
   consistency), obsolete-hash cleanup and a written track-format reference in the tool README.
5. **Gate A: device validation**: physical iOS Safari (installed + browser) context lifecycle,
   sustained playback, scroll over canvas; DQS shader on Apple GPUs and curl/RDL joint folds
   vs the Blender reference;
   Android Chrome parity; trainer review of both movements. Ship default-on for the two pilot
   exercises only after this passes.
6. ✅ **Ten-movement trial on the shared rig**: tracks for `goblet squat`, `bench press`,
   `push-up`, `bulgarian split squat`, `lat pulldown`, `kettlebell swing`, `dead bug` and
   `plank` (a setup that settles into a hold, `loop: false`), plus `bench`, `kettlebell`,
   `lat-bar` (with cable) and `pulldown-seat` props. Track v2 adds named props per attachment,
   static scene props, per-track framing and holds; `pose.py` adds the shared FK/IK toolkit.
   Measured: mannequin 190,308 B (113,948 gzip); six props 40,106 B gzip total; ten tracks
   1.4–5.5 kB raw (mean 3.3 kB, all whole-body motion except curl/RDL). Projected 742-catalog
   total ≈ 2.7 MB raw at the mean track (≈ 4.3 MB if every track were the largest), above the
   earlier ~1.5–2 MB estimate but inside the 12 MB cache. Findings for Gate B: two-influence DQS
   held at every fold in the ten (overhead shoulders, deep knees and hips, floor-loaded elbows)
   with no rig change; the rigid closed hands cannot open a palm, so push-ups and planks are
   shown on fists and forearms; the rest hand is supinated, so the RDL grip reads underhand.
7. **Curated 64 authored. Gate B and trainer review remain open.** The eight batches add
   54 demos to the ten-movement trial. The 17-joint rig includes two shoulder blades. Cable
   lines follow the interpolated grips, and animated equipment shares the body's playback
   position. Re-run Gate A on current iOS and confirm the skinning verdict across the ten
   trial movements. Record physical-device results and trainer sign-off separately.

   The active 3D manifest totals 649,535 B before HTTP compression. The mannequin is
   190,572 B (121,573 B gzip), the 36 props total 221,904 B (83,996 B gzip), and the
   64 tracks total 237,059 B. Walking lunge is the largest track at 9,363 B. The previous
   mannequin, pulldown seat and pulldown track are retained for clients awaiting reload
   and excluded from these figures.
8. **Full 742 catalog**: templates & swaps, then the long tail, tracking authored/reviewed
   coverage. Using the current props and mean track size projects ~3.2 MB before HTTP
   compression, inside the 12 MB cache. Account for new equipment as it is added. Settle the MP4
   fallback coverage (open question 2) and optional "save all demos offline" (open question 4).
