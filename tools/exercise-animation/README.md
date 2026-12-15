# Exercise animation authoring

For the 64 interactive demos, start with the [shared WebGL rig](#shared-rig-webgl-prototype).
The offline renderer below produces the dumbbell curl and barbell Romanian deadlift MP4 studies.
The app build and test commands do not invoke Blender or Python.

## Reproduce the MP4 studies

Run from this directory on Linux with Node 26 (native TypeScript stripping), uv,
and FFmpeg with libx264 and ffprobe on PATH. The reference run used Node 26.15.0
and CPython 3.13.18. Blender runs through the bpy wheel, without a GUI.

```sh
uv venv --python 3.13.18 .venv
uv pip install --python .venv/bin/python -r requirements.txt
out="${HOME}/exercise-demo/v4"
mkdir -p "$out/curl" "$out/rdl"
node export-body-paths.mjs > "$out/curl/body.json"
cp "$out/curl/body.json" "$out/rdl/body.json"
.venv/bin/python render.py "$out/curl" > "$out/curl/render.log"
.venv/bin/python reviews.py "$out/curl"
sh encode.sh "$out/curl" ../bicep-curl
.venv/bin/python render.py "$out/rdl" --rdl > "$out/rdl/render.log"
.venv/bin/python reviews.py "$out/rdl" --rdl
sh encode.sh "$out/rdl" ../romanian-deadlift
```

Use a fresh output directory for each study. The export overwrites matching filenames.
For a pose check, append frame numbers such as `1 19 37` to the render command.
Each run also renders a side view at peak contraction. Review assembly and encoding
require all 72 frames. The render log includes elapsed seconds before resizing and encoding.

## Editing

- The Node exporter reads the application artwork. The atlas consumes its absolute
  quadratic paths, mirrors paired trunk shapes and wraps the limbs in local coordinates.
  It samples at 3× and downsizes with Lanczos. Coordinate landmarks live in `atlas.py`.
- `figure.py` defines profiles in metres with Z up and the chest facing negative Y.
  Voxel remeshing joins the forms. Connectivity and manifold checks run before UV assignment.
  `rig.py` binds the rest mesh with smooth transitions and dual-quaternion deformation.
- `equipment.py` attaches each grip to its hand bone. The level bar follows the right hand.
  The trainers attach to the feet. An open palm would need a separate hand model.
- `exercises/bicep_curl.py` sets the working muscle and keys a full cycle with a
  duplicate closing key at frame 73. Only frames 1 through 72 are encoded.
- `exercises/romanian_deadlift.py` solves the leg chain from planted ankles and rotates
  the trunk about the hips. The symmetric ascent reuses the descent in reverse order.
- `materials.py` controls the matte shading, rim and floor. `render.py` sets the camera
  and renders 960 px stills. `reviews.py` downsamples to 480 px, assembles the five-pose
  sheet and compares against sibling studies when available (`v3/019.png` for curls,
  `map/frames/romanian-deadlift/037.png` for deadlifts). The GIF is for review only.

Before reusing the rig, check the atlas from the intended camera angle and inspect
joint folds and equipment clearance throughout the new motion.

## Shared-rig WebGL prototype

The WebGL export uses the same pinned Python environment as the offline renderer.
With the virtual environment active, run `python export_webgl.py` in this directory.
On Windows the equivalent command is `.venv\Scripts\python.exe export_webgl.py`.
It uses headless Blender through bpy. It needs neither FFmpeg nor rendered frames.
Run from a clean checkout to see which hashes change. The exporter writes
content-addressed files to `public/exercise-media` and updates the filenames
and on-disk byte counts in `src/data/howtos/rig.json`. It leaves previous
assets alone. Retain the previous release's hashes through the rollout.
An older tab can still request a demo for the first time while the reload
prompt is visible. The worker prunes obsolete cache entries on activation.
For the 17-joint rig transition, the old mannequin, pulldown seat and
pulldown track remain on disk outside the new manifest.

After decimation, long edges crossing the elbow bend are split before
unwrapping and binding. Shoulder weights blend across the arm and trunk
UV charts, tapering toward the armpit. Hands and shoes stay rigid.
Hand-held equipment GLBs (`dumbbell`, `barbell`, `kettlebell`, `lat-bar`) are
centred at the grip or bar midpoint. Scene equipment (`bench`, `pulldown-seat`)
is centred on the floor under its middle. `export_webgl.PROPS` combines the
rigid prop builders. The exporter registers animated mechanisms separately
and includes only props in use in the manifest.
Positions use signed normalized shorts at two metres per unit, decoded in
the inverse bind matrices or prop node scale. Normals and weights occupy
one byte per component. The UV atlas uses signed normalized shorts with
0.5 subtracted from U to allow rear seam wrapping. The viewer restores this
offset and paints muscle paths at runtime. The web atlas compresses the lower
trunk contours above the leg chart boundary.

### Authoring a movement

Each module in `exercises/` sets `NAME` (the library key), optional
`VARIANT`, `FRAMES`, `ACTIVE` muscles and optional `LOOP = False`, and its
`animate(rig)` keys the pose and returns the attachments as
`(prop, joint or None, placement)`. `pose.py` holds the shared toolkit:
world-space rotations about joints, pelvis placement by hip midpoint,
two-bone IK with pole vectors (`reach`, `leg`), hand orientation by
pointing direction and palm (`hold`, with half the twist carried by the
forearm), prop placement in a joint's rest frame, eased reps and periodic
Hermite curves, and a bisection `solve` for contact constraints. The
exporter prints floor clearance, the lowest skin point and the framing for
each track. Solve contacts (floor, bench, toes) from geometry rather than
nudging per frame, and fix joint deformation in `rig.py` rather than
around it in one movement.

Squats, lunges and step-ups share `squats_pose.py`. It balances the lifter
and load over the feet and rolls each shoe over its forefoot. Run
`python squats_check.py` to check foot slip, floor and equipment contact,
grip drift, joint speed and loop seams on the posed mesh. It exits with
a nonzero status if any measurement exceeds its limit.

Run `node tools/exercise-animation/check-leg-machines.mjs` from the repo root
for the seated machines. The [leg machines](leg-machines.md),
[presses](notes/presses.md), [cables](cables.md) and
[conditioning](CONDITIONING.md) notes cover equipment and contact checks.
After exporting, run `pnpm howto-status` and the rig tests to verify coverage,
content hashes and cache budgets. Compare decompressed rotations when moving
between Windows and Linux. Rounding a component by one quantization unit
can change a track's hash even when the poses look identical.

The viewer converts the 17 bone matrices to dual quaternions once per draw
and blends them in the vertex shader. Keep the mesh transform at identity
and animate rigid joints only. The shader removes the shared 2× position
scale before extracting rotations and restores it on positions only.
Weights are stored strongest first, with at most two joints per vertex.
Update the exporter, shader and asset tests together if those assumptions
change. Check joint folds against the Blender reference when adding movements.

### Lat pulldown

Follow the canonical `lat pulldown` in `src/data/howtos/howtos.json`.
[NASM's coaching instructions](https://www.nasm.org/resource-center/blog/training/the-biomechanics-of-the-lat-pulldown-muscles-grip-and-form)
describe a stable, slightly reclined torso, shoulders lowering before the
elbows drive down and the bar approaching the upper chest.
[Mayo Clinic's machine demonstration](https://www.mayoclinic.org/healthy-lifestyle/fitness/multimedia/lat-pull-down/vid-20084683)
cues a lifted chest, shoulder blades coming together and a controlled return.
The 5° to 13.5° hip pivot is an illustration choice for this demo. Keep
the back straight and the hip midpoint fixed. Check the rear contours in
spine space so leaning or bending the elbows alone cannot pass the test.

## Motion track format v2 (`.track`)

Inflate the zlib-wrapped DEFLATE stream and decode one UTF-8 JSON object.
Coordinates use the right-handed glTF frame with +Y up and the mannequin
facing +Z. Joint rest axes match the model axes.

| Field | JSON type | Meaning |
| --- | --- | --- |
| `version` | integer | `2` (readers keep supporting `1` for one release). |
| `durationMs` | positive integer | Samples are 50 ms apart: `N * 50` for looping tracks, `(N - 1) * 50` when `loop` is `false`. If an MP4 exists for the same key, its duration must match. |
| `loop` | boolean (optional) | Defaults to `true`. `false` plays once and holds the last sample (e.g. `plank`). |
| `view` | 4-number array | `[x, y, z, half]`: orbit centre in metres and half-size of the square orthographic frustum, computed over all sampled poses with props. |
| `muscles` | sorted array of strings | Highlight drawable regions from the canonical entry. Use `[]` only if it has no drawable regions, including supporting muscles. The atlas stays neutral and the caption says “drag to rotate”. |
| `attachments` | array of objects | Each `{"prop": string, "joint"?: string, "offset": [x, y, z], "rotation"?: [x, y, z, w]}` places a prop from `rig.json`'s shared `props` table. With `joint`, `offset`/`rotation` are joint-local and follow the bone; without `joint`, it is a static scene prop in model space. Omit `rotation` when identity. |
| `root` | non-empty array of integer triples | Each `[x, y, z]` is an offset from the pelvis rest position in 0.1 mm units. Multiply by 0.0001 to get metres. |
| `rotations` | object keyed by joint name | Each value is an array of integer quaternions `[x, y, z, w]` in parent-local space, scaled by 32767 and kept in one hemisphere from sample to sample. Normalize each quaternion before sampling. |

Use exact rig joint names in both `attachments` and `rotations`. The current
rig has `pelvis`, `spine`, `head` and the paired `scapula`, `arm`, `forearm`, `hand`,
`thigh`, `shin` and `foot` joints with suffixes `-1` and `1` (e.g. `hand-1`,
`hand1`). Every rotation channel is optional. Omitted joints retain their
rest rotation and follow their parent. Each scapula sits between the spine and
upper arm. Its identity rotation preserves the original arm pivot. Rotate it
before solving the arm with `hold` so the hand reaches from the moving shoulder.
Upper-back vertices blend spine and scapula, then the cap blends scapula and arm.

The manifest (`src/data/howtos/rig.json`) lists every prop once under `props`
with its on-disk bytes, and each demo names the `props` it needs, its optional
equipment `variant`, `track` and `trackBytes`. A demo with no props (`push-up`,
`dead bug`, `plank`) shows the body alone over the floor contact patch.

Let `N = root.length`. Each included rotation channel has exactly `N` samples.
Interpolate translation linearly and rotations with shortest-arc SLERP.
Looping tracks wrap from sample `N - 1` to sample `0` without a duplicate
closing sample; `loop: false` tracks clamp at `N - 1`.

For moving equipment, see [conditioning authoring notes](CONDITIONING.md).
Independent parts use a single standard glTF animation inside their prop
GLB. Sample it at the same normalized phase as the v2 track, including on
seek. Exactly 100% is phase zero for a loop and the final pose for a hold.

Bump `version` for any format change. Readers must support the previous
version for one release (v1 attachments omit `prop` and use the demo's first
prop) and reject unknown versions.

## Verification

Run `pnpm howto-status` from the project root for text, 3D and MP4 coverage.
Use `pnpm howto-status --all` to include every text-only canonical key.

Run `pnpm test` for asset hashes, budgets and track
checks. Run `pnpm exec playwright test e2e/howto.spec.ts` for offline replay,
context recovery and screenshots under `test-results`. Both themes show
peak curl flexion and the deepest hinge at 50% of the cycle from the front,
three-quarter, side and back views; every other demo is shot at its key
pose (the backswing, one dead bug extension, the held plank). Browser tests use mobile Chromium
emulation. Check scrolling, sustained playback and context recovery on
physical iOS devices before rollout.
