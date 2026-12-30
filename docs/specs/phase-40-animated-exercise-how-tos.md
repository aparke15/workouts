# phase 40: animated exercise how-tos

> **Background:** Built from the [animation technical spike](phase-27-animation-spike.md) and
> [detailed implementation plan](phase-27-animation-plan.md) produced after phase 27. Those
> documents record the pre-rendered MP4 direction. Slices 1–3 shipped it in #112.
>
> **Architecture pivot (13 December 2026).** A follow-up prototype replaced per-exercise video
> with one **shared, quantized, skinned rig** rendered on demand in WebGL. Each exercise
> contributes a deflate-compressed **skeletal track**. The two prototypes used 1.3–1.8 kB. Phase 40 targets
> this **Shared-Rig WebGL 360°** architecture. The MP4 pipeline remains as the fallback path.
> See [measured prototype results](#measured-prototype-results) and
> [architectural constraints](#architectural-constraints).

## goal
Show what a built-in exercise looks like in motion without leaving the app, from any angle,
while keeping the phase 27 text how-tos instant and 100% offline from first install. The lifter
can orbit the 3D mannequin through 360° to see the app's own muscle contours
(`src/ui/bodyPaths.ts`). Tapping "play demo" loads the movement and caches it on the device
for repeat offline playback.
Holds play the setup once and settle into the final pose. All 807 built-in exercises have
written guides, interactive demos and silent MP4 fallbacks. The catalog has 628 loops. The other
222 demos play once. Most are setups into holds. The rest are mainly Olympic lifts, jumps,
carries and sled work. See [the rollout](#suggested-slices) for current asset sizes and
[the authoring guide](../../tools/exercise-animation/README.md) for the export and review workflow.

> **owner decision (non-goal).** `workouts-plan.md` lists "exercise videos" under non-goals.
> Phase 27 ships text-only how-tos plus an outbound demo search link. Before moving phase 40 into
> "next", record a narrow exception for short, silent, original movement illustrations of built-in
> catalog exercises (no user uploads, no third-party embeds, no streaming API). The exception
> covers both the 3D demo and its MP4 fallback.

## measured prototype results
Measured on the `feat/phase-40-webgl-360-*` prototype (commit "Prototype on-demand 360°
exercise demos with a shared quantized rig") for `bicep curl` and `romanian deadlift`. Sizes are
gzip in decimal kB, as Node's `zlib.gzipSync` reports them (the budget tests use the same call).

| Asset | Prototype (LBS) | Initial DQS | Loaded |
| --- | ---: | ---: | --- |
| Main entry chunk delta | **−7 B** gzip | ≈ 0 (201.68 kB total) | always (no regression) |
| Three.js viewer chunk (`exerciseViewer-*.js`) | **155.6 kB** gzip | 157.3 kB | once, on first play |
| `fflate` inflate (shared chunk, already a dependency) | **2.8 kB** gzip | unchanged | once, on first play |
| Mannequin `.glb` | **111.6 kB** gzip, 8,968 tris | 121.6 kB, 9,724 tris | once, on first play |
| Equipment `.glb` (dumbbell + barbell together) | **29.7 kB** gzip | unchanged | once per prop |
| Skeletal track per exercise (72 samples, 3.6 s) | **1.29–1.75 kB** gzip | unchanged | per exercise |
| Track export time | **~20 ms** per track | unchanged | authoring only |

The "Initial DQS" column follows the joint-volume follow-up ("Preserve joint volume in the shared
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
  `GLTFLoader.parseAsync` and track inflate via `fflate.unzlibSync` (~5 kB per track on average). No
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
- **Track** (`<exercise>.<hash>.track`), format versions 2 and 3: UTF-8 JSON compressed with zlib
  DEFLATE. Fields: `version`, `durationMs`, optional `loop: false`, `view` (`[x, y, z, half]`:
  orbit centre and orthographic half-size covering every sampled pose and prop), optional
  `elevation` (degrees above horizontal for the exercise camera), optional `azimuth`
  (degrees from the front for the three-quarter preset), `muscles`
  (body-map muscle groups to highlight), optional `workingSide` (sign of the working side's
  rest X coordinate, −1 or 1), `attachments` (`{ prop, joint?, offset, rotation? }`:
  joint-local placement when `joint` is set, otherwise a static scene prop in model space;
  `rotation` is xyzw and omitted at identity), `root` (pelvis translation deltas in 0.1 mm
  units) and `rotations` (joint name → local xyzw quaternions scaled by 32767, hemisphere-
  continuous). Samples are 50 ms apart. A looping track wraps to sample zero
  (`durationMs = samples × 50`); a `loop: false` track plays once and holds its last sample
  (`durationMs = (samples − 1) × 50`). Omitted joints stay at rest. glTF axes throughout. The
  track names no Three.js type, so any skinning runtime can consume it. Version 3 supports
  swivelling attachments and fixtures built from simple shapes with fixed, joint-local or
  independently animated anchors. Ropes and bands maintain their cross-section around bends.
  Optional hand shapes let a palm plant on the floor without changing the grip in other demos.
  A unilateral movement can light a subset of its targets bilaterally. The viewer still reads
  version 1 (`{ joint, offset }` attachments of the demo's only prop, default framing) for one
  release.
- **Manifest** (`src/data/howtos/rig.json`): `mannequin` + `mannequinBytes`, a shared
  `props[name] = { file, bytes }` table, plus
  `demos[libraryKey] = { variant?, props: [name…], track, trackBytes, preview? }` (on-disk byte
  counts written by the exporter, enabling exact "save offline" sizes). Bodyweight demos list no
  props. `preview` (between 0 and 1) marks the key pose of a one-shot demo that finishes standing.
  It is keyed and resolved exactly like `animations.json`: built-ins only, own-property lookup,
  safe hashed basenames.
- **Skinning.** The viewer uses **dual-quaternion skinning** to preserve volume at elbows,
  shoulders and hips. Today this is a patch of the Three.js `MeshStandardMaterial` vertex shader
  (`src/ui/exerciseSkinning.ts`): once per draw it converts the 17 bone matrices to a 34-`vec4`
  dual-quaternion palette and blends the two influences per vertex, aligned to the same
  hemisphere. At deep bends the displacement from the straight blend has a soft 60 mm limit.
  The offline renderer and contact solver use the same blend in `skin.py`.
- **Future viewer swap.** Because rig and tracks are engine-agnostic, the ~157 kB Three.js chunk
  can later be replaced by a purpose-built **~8–14 kB WebGL2 DQS viewer** (GLB subset parser,
  the same DQS vertex shader, one prop shader, orthographic camera, Canvas2D atlas). The DQS
  maths already exists, so the swap is now motivated by first-play bytes, not deformation
  quality. It would need no change to any published asset or manifest. Any format change bumps
  `version` and keeps the reader backward-compatible for one release.

### 3. live body-map theming via Canvas2D UV atlas
- The skin texture is **painted at runtime** by `paintAtlas` (`src/ui/exerciseTexture.ts`) into a
  768 × 2304 canvas (trunk, arm and leg charts). `src/ui/exerciseContours.ts` fits the control
  points in `src/ui/bodyPaths.ts` to each region, then smooths them. Each trapezius crosses
  the shoulder ridge from the collar to the back. Blender and the viewer use the same fitted
  contours and bounds in `src/data/howtos/charts.json`. The drawing fades as a surface
  turns away. At tight folds the viewer also checks the silhouette of the posed mesh.
  It uses a one-byte-per-pixel mask without depth or multisampling and leaves a neutral
  pixel between the ink and the background.
- Colors come from live CSS tokens (`--accent`/`--color-hit` for highlighted muscles,
  `--color-line`, `--color-faint`, `--color-raised`, `--color-panel`). A `MutationObserver` on
  `data-theme`, `data-scheme` and `style` repaints the atlas, so all 26 themes and light/dark
  schemes work with **zero per-theme assets**. This replaces the MP4 pilot's single dark panel.
- Highlighted regions come from the track's `muscles`. They must be a subset of the entry's
  `mainMuscles(entry)`, or a reviewed supporting region from `entry.muscles`. A highlight means
  "notice this muscle", never measured activation or the lifter's training volume.
- For unilateral tracks, a mask in the atlas alpha channel lets the shader highlight the
  working side even when the hands cross the centre line. The default and side views turn
  toward that side. Alternating and bilateral movements use both sides.
- Editing `scripts/body-art.ts` / `bodyPaths.ts` changes the 3D demo automatically. The
  mesh test checks that every fill and stroke stays on its chart and clear of its neighbours.

### 4. 360° interaction that never fights the scroll
- The canvas uses `touch-action: pan-y` (`touch-pan-y`). Vertical swipes scroll the how-to
  sheet natively. Only **horizontal** drags orbit the camera, after a 5 px dead zone and with
  pointer capture. One full canvas width equals one full turn.
- **Angle snap pills** (`front`, `3/4`, `side`, `back`, each a 44 px target, `aria-pressed`)
  animate the yaw along the shortest arc. Dragging clears the active pill. The default view is `3/4`.
  Back-focused lifts, shrugs, hinges and calf work start from a rear three-quarter angle.
- **Muscle view** freezes playback and shows the same highlighted mannequin standing without
  equipment. This exposes muscles that face the floor or a pad. It supports orbiting and angle
  snaps without fetching another asset. The starting angle depends on the upright muscle
  regions independently of the exercise camera. The **both** preset shows front and back
  together in one WebGL context, including when a profile hides the abs or lower back.
  Toggling back restores the exercise's angle, progress and playback state. Play or seek also
  returns to the movement. Cardio-only entries omit the toggle because they have no drawable
  muscle target.
- When a how-to opens over an exercise form, Escape closes the guide and leaves the entered
  name, notes and settings in place. A second Escape dismisses the form.
- Each exercise has a fixed camera elevation. A higher angle shows the chest over the bar,
  the upper back during rows, the shoulders during raises and the abs in supine poses.
  The pull-up station uses a starting angle that keeps both elbows clear of the posts.
  An orthographic frustum keeps head, feet and both bar ends in frame throughout the orbit.
  Yaw is the only free axis.
- Play/pause button plus a `demo position` range scrubber. Seeking pauses.
- `prefers-reduced-motion: reduce` starts paused on a representative pose, snaps angle changes
  instantly, and pauses if the preference flips mid-play. The pose is 25% into a loop, the end
  of a hold or the `preview` of a jump or carry. Playing a one-shot demo from that pose starts
  at its setup. The MP4 fallback follows the same rules.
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
- All built-ins have a fallback. The first 40 MP4s use the Blender authoring scenes. The other
  702 use the exported tracks and the app's own renderer in headless Chromium. A stationary
  close-up helps when the exercise hides a target against a pad or the floor. Playback of the
  3D track remains independent of MP4 availability.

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
  part of `pnpm build`). It exports the shared rig, props and tracks (`export_webgl.py`).
  The headless viewer (`render-clips.mjs`) renders the exported motion for FFmpeg.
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
  "mannequin": "mannequin.fff9ce231d99c601.glb",
  "mannequinBytes": 221064,
  "props": {
    "dumbbell": { "file": "dumbbell.b25100017faa21fc.glb", "bytes": 26604 },
    "bench": { "file": "bench.923b4dcaea465ec1.glb", "bytes": 5444 }
  },
  "demos": {
    "bicep curl": {
      "variant": "dumbbells", "props": ["dumbbell"],
      "track": "bicep-curl.84bf93d66b810c37.track", "trackBytes": 1382
    },
    "bulgarian split squat": {
      "variant": "dumbbells", "props": ["bench", "dumbbell"],
      "track": "bulgarian-split-squat.13d4a671cb1b796d.track", "trackBytes": 5498
    },
    "plank": { "props": [], "track": "plank.950252f533cf9ce3.track", "trackBytes": 1737 }
  }
}
```
`src/data/howtos/animations.json` (MP4 fallback) uses `workout-guy/exercise-animations@1`
with entries `{ file, variant?, bytes, durationMs, loop?, preview? }`. Duration, loop policy,
preview pose and equipment variant match the 3D demo. A clip with `loop: false` plays the setup once and holds the final
pose until replay. Omitting `loop` retains the usual repeating playback.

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
- **Size discipline:** the active rig, props and 807 tracks total 4.50 MB before HTTP
  compression. Each further track averages 5 kB. The 40-clip / 12 MB LRU ceiling stays on `exercise-clips-v1`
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
- Holds and isometrics (`plank`, `hollow body hold`): the track is a short setup into a
  static pose and stops there. The scrubber still works and nothing loops misleadingly.

## tests
unit (vitest):
- `exerciseAnimation.test.ts` (from Slice 2): canonical/alias lookup, rejects shared/related/
  free-text, unsafe filenames; MP4 manifest file/hash/byte agreement.
- `exerciseContours.test.ts` measures upper-trap coverage on the exported shoulders and checks
  contour overlap, shared limb UVs and the centre seam at the hips.
- `exerciseRigGrips.test.ts` checks bar and wrist positions, steady elbows, grip widths, shoulder
  elevation and setup into the dead hang at keys and between them.
- `exerciseMotion.test.ts` covers playback across the catalog. A timed exercise may loop only if
  it is listed as repeated movement. A one-shot demo comes to rest on its key pose or names a
  `preview`. Named holds stay still in the finished position, and the levers, planche and flag
  finish straight. No joint may jump between neighbouring samples.
- `exerciseRig.test.ts`: GLB header/length, single embedded buffer, `KHR_mesh_quantization` only,
  triangle and gzip budgets, hash = filename. Track: version, `durationMs` matches the MP4
  manifest, expected highlighted muscles and attachment counts, attachments and rotation joints exist in the rig, sample
  counts agree, quaternions normalized at 32767.
- Both manifests cover exactly the canonical built-in keys. Tests check unique track and video
  hashes, matching durations and loop policies, alias resolution, muscle membership and total
  catalog size. The contact and equipment tests sample between keys, including heel pivots,
  hand plants, knee drive direction, cable grips and the radius of flexible bands.
- Add build checks: main-chunk budget holds, the viewer chunk is not precached, it contains no
  `WebAssembly`/`new Worker`, and generated `sw.js` contains the `exercise-3d-v1` route.

authoring CI:
- `export_webgl.py` is deterministic: re-export from a clean checkout yields identical hashes.
- `register-clips.mjs` uses ffprobe to check one H.264 stream, `yuv420p`, 480×480, 20 fps,
  frame count and duration. `check-clips.py` decodes the registered videos to check playback,
  margins, movement and target visibility on the encoded frames.
- `pnpm howto-status` (or a sibling) reports 3D and MP4 coverage per canonical key.

e2e (playwright, production build) + physical devices:
- `e2e/howto.spec.ts`: zero demo requests during logging and picker search; first play online,
  reload offline, replay from `exercise-3d-v1`; unseen exercise offline says unavailable; forced
  context loss/restore; angle pills and horizontal drag change the view while vertical swipe
  scrolls; reduced motion stills and one-shot replay in 3D and video; `use video` fallback; swap cancellation. Screenshots per theme scheme
  at 50% of the cycle (peak curl flexion, deepest RDL hinge) from all four angles, with zero
  shader/`WebGLProgram` console errors. Pixel checks verify both upper traps on a shrug
  and a neutral resting arm on the single-arm hammer curl in each scheme. The standing view
  must show a highlight for every targeted exercise, then restore the previous frame.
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
2. **MP4 fallback coverage at scale** is implemented for every built-in exercise.
   Media continues to load on demand.
3. **Custom viewer timing**: DQS already ships as a Three.js shader patch, so the custom
   ~8–14 kB WebGL2 DQS viewer is purely a byte win. Do it only if first-play size or Three.js
   upgrade churn becomes a problem, or proactively before the curated 64 to recover ~145 kB of
   first-play bytes?
4. **Optional offline pack**: offer a removable download of all the interactive demos in
   addition to cache-on-play?
5. **Holds and stretches** use setup-into-hold tracks with matching video playback.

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
- `src/ui/exerciseTexture.ts` and `src/ui/exerciseContours.ts` fit and paint body-map contours
  using the chart definitions in `src/data/howtos/charts.json`.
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

   The active 3D manifest totals 656,124 B before HTTP compression. The mannequin is
   190,572 B (121,573 B gzip), the 36 props total 222,200 B (84,048 B gzip), and the
   64 tracks total 243,352 B. Walking lunge is the largest track at 9,363 B. The previous
   mannequin, pulldown seat and pulldown track are retained for clients awaiting reload
   and excluded from these figures.
8. **Shared figure refit and first 16 imported movements.** The 80 authored demos include
   four shrug variations, two hangs, six curl variations and four raises beyond the curated
   set. All 16 have MP4 fallbacks. Twenty-four curated exercises have videos on the new figure,
   including all ten trial movements. The plank rises from supported knees and stops on
   the hold. Its video includes a front view of the otherwise hidden abs. Physical-device
   and trainer review remain open.

   The figure has 9,920 triangles and 5,514 vertices. Its GLB is 196,260 B (115,240 B gzip).
   The 36 props total 222,200 B and the 80 tracks total 273,466 B. Active 3D assets total
   691,926 B before HTTP compression. The 40 MP4s total 3,821,036 B. These measurements
   exclude older hashes kept for open tabs.
9. **Full catalog.** All 64 curated and 678 imported exercises have individual motion tracks
   and videos. The mannequin with open hand shapes is 221,064 B (125,173 B gzip). The 36 props
   total 222,200 B. The 742 compressed tracks total 3,637,485 B, ranging from 794 to 14,616 B.
   The active 3D assets total 4,080,749 B before HTTP compression, excluding previous hashes.
   The videos for the 559 loops and 183 one-shot demos total 58,191,012 B. They contain
   55,919 frames, or 46 minutes and 35.95 seconds at 20 fps.
   Trainer review and the physical-device checks remain separate from automated coverage.
10. **Plyometrics.** 108 more exercises bring the catalog to 850. A cone, a hurdle, a tire and a
   sledgehammer make 40 props, which total 235,344 B (under 90,000 B gzip). The 850 tracks total
   4,236,736 B, and the active 3D assets 4,693,144 B. The videos total 67,245,775 B and 51 minutes
   40 seconds. The coverage test still holds the 3D catalog to the 12 MiB an on-device clip cache
   may use, with every demo counted at the size of the largest track. 850 demos leave 14,266 B a
   track, so `rope climb` and `inchworm` lost five samples each and `sled push`, at 14,154 B, is now
   the largest. More exercises will need smaller tracks again.
11. **Duplicates.** 43 entries that repeated another one were merged into it, which leaves 807. The
   old names are aliases, so they open the kept exercise's demo. `treadmill` and `elliptical`
   took over the highlighted muscles, camera and video of the entries merged into them. The 807
   tracks total 4,040,110 B, the active 3D assets 4,496,518 B and the videos 64,099,464 B
   (49 minutes 5 seconds). The removed files stay on disk for tabs that haven't reloaded.
