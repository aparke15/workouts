# Exercise animation authoring

All 807 built-in exercises have a written guide, an interactive demo on
the [shared WebGL rig](#shared-webgl-rig) and a silent MP4 fallback. The
588 loops wrap continuously. The other 219 play once and stop. Most are
setups into holds. The rest are mainly Olympic lifts, jumps, carries and
sled work. The normal app build and tests need neither Blender nor Python.

## Render from the interactive demo

Use Node 26, uv, CPython 3.13 and FFmpeg with libx264 and ffprobe on PATH.
Blender runs headlessly through the pinned bpy wheel. From this directory in
a POSIX shell, including Git Bash on Windows, run the following. The reference
run used Node 26.15.0 and Python 3.13.18.

```sh
uv venv --python 3.13.18 .venv
uv pip install -r requirements.txt
python=.venv/bin/python
if [ -f .venv/Scripts/python.exe ]; then python=.venv/Scripts/python.exe; fi
pnpm exec playwright install chromium
exercise="banded push-up"
out=out/pushup-review
"$python" export_webgl.py --only "$exercise"
node render-clips.mjs "$out" --stills "$exercise"
node render-clips.mjs "$out" "$exercise"
node register-clips.mjs "$out"
"$python" check-clips.py "$exercise"
```

Use a fresh output directory for each batch. The registration step picks up
every MP4 in it. Check the stills before encoding. For a difficult contact,
use `--stills --phases=0,0.35,0.5,0.75,1 --view=85,17` to sample specific
parts of the movement from a different azimuth and elevation in degrees.
The review angle has no effect on the shipped clip.

The renderer bundles `video-stage.mjs` with Vite in memory and runs it in
headless Chromium. It loads the same rig, motion, skin shader and equipment
as the app. It fits one camera to the entire movement, adds a small muscle
view where the movement hides a target, and sends 960 px frames to FFmpeg.
The result is a silent 480 × 480 H.264 video at 20 fps.

- `export_webgl.py --only` takes one or more canonical names. Use
  `--family pushups planks` to update every movement in those modules or
  omit the selector to rebuild the entire rig and catalog.
- `render-clips.mjs` accepts names, `--missing` for demos without an MP4,
  or `--all` for the whole catalog. If an encode is interrupted, the renderer
  retries that clip once from frame one. Only a successful encode replaces
  the MP4. Use `--resume` to skip completed filenames when continuing a
  stopped batch with unchanged inputs.
- `register-clips.mjs` checks the video stream, size, duration and frame
  count against its track. It writes content-addressed files and replaces
  the manifest after the batch passes.
- Run `check-clips.py` without names to compare the two sets of keys and
  decode every registered frame. It checks the stream format, timing,
  framing, motion and muscle visibility, including neutral cardio demos.

### Blender renders

The first 40 videos were rendered in Blender. For those authoring modules
the original offline render path is also available after the setup above.

```sh
exercise="dumbbell shrug"
slug=$(printf '%s' "$exercise" | tr ' ' '-')
out=out/clips
dir="$out/$slug"
mkdir -p "$dir"
node export-body-paths.mjs "$dir/body.json"
"$python" render.py "$dir" --exercise "$exercise" > "$dir/render.log"
"$python" reviews.py "$dir"
sh encode.sh "$dir" "../$slug"
node register-clips.mjs "$out"
```

Use a fresh folder for each exercise. `render.py --help` lists the camera
setups. For a pose check, append frame numbers such as `1 19 37` to the
render command. Run a complete render before review and encoding. Check the
five-pose sheet, side view, highlight, grip and joint folds before registering.
The GIF is for review only. `register-clips.mjs` checks every MP4 in the batch
against its exported track with ffprobe, writes hashed assets and updates
`src/data/howtos/animations.json`. A clip can be registered on its own by
using a batch directory containing just that MP4.

The renderer keys poses at 20 fps. A 72-sample loop has a duplicate closing
key at frame 73 that stays out of the video. A setup into a hold has a terminal
sample at the end of the last video frame. For example, the 91-sample dead
hang plays 90 frames and stops. `render.json` supplies the frame count to
review and encoding. MP4 variant, duration and loop policy must match 3D.

## Editing the figure and materials

- `src/ui/exerciseContours.ts` fits the quadratic control points in
  `src/ui/bodyPaths.ts` to angles and heights on the trunk, arm and leg.
  The upper traps join the front collar and back over each shoulder.
  `src/data/howtos/charts.json` holds the chart rows, bounds in mm and
  stroke widths shared by Blender and the viewer. `export-body-paths.mjs`
  emits the fitted contours for `atlas.py`. Re-export them after editing
  either the body map or the fit.
- `figure.py` works in metres with Z up and the chest facing negative Y.
  It joins the sculpted profiles, mirrors the surface, welds the centre
  and assigns the UVs. `rig.py` assigns skin weights. `skin.py` poses
  vertices for contact checks, framing and offline rendering using the
  same two-joint blend and soft 60 mm bulge limit as `exerciseSkinning.ts`.
- The palm continues the forearm surface through the wrist. `equipment.py`
  attaches the curled fingers, thumbs and shoes to the skeleton. Free weights
  and floor equipment use the exercise's rest-frame placements in both
  renderers. A single hand carries a rigid bar through the two grips.
- `materials.py` and the live shader soften the drawing as the surface turns
  away from the camera. At a sharp bend the last triangle can still face
  the camera. The viewer draws just the skin into a single-channel buffer
  at the canvas resolution. It keeps the outermost pixel neutral wherever
  a neighbouring pixel falls outside the body. Both passes use the same
  vertex shader and joint transforms.
- `render.py` defines the cameras, floor contacts and 960 px renders.
  `reviews.py` downsamples to 480 px and flags any frame with
  less than 10 px of clearance around the figure or equipment. Only the
  pulldown cable may exit the top of the shot. The plank video includes a
  front view of the abs because the floor hides them throughout the hold.

## Shared WebGL rig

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
offset and paints muscle paths at runtime. Keep the chart joins in neutral
skin. The mesh test checks that every stroke fits and that both limbs can
use the same UV tile.

### Authoring a movement

The 770 additions in `variations/` share movement families. Each sampler
returns a `Frame` for a normalized phase, including the pose, active hand
shapes, attached props and any equipment built from primitives. Register
the canonical guide name with `add()` and import the family in
`variations.catalog()`. The default highlight uses the entry's drawable
primary muscles. An explicit selection must belong to that entry.

A static hold must end in the held position. Pass `loop=False` if the sampler
stops there. If it goes through the hold and back out, `until=0.62` ends the
demo at that phase and `dwell=8` adds still samples. Both keep the speed of
the setup. Changing `loop` alone can freeze the demo on its starting pose.
Jumps and carries that finish standing also need `preview`, the position
from 0 to 1 shown before playback under reduced motion. Modules in
`exercises/` set `PREVIEW`. The exporter writes it to `rig.json` and
`register-clips.mjs` copies it to `animations.json`. A change to `preview`
alone needs no new video, but register a clip to update the second manifest.
`exerciseMotion.test.ts` checks these rules and looks for joints that jump
between samples. See
`variations/dogs.py` for a transition with planted palms and
`variations/presses.py` for shared equipment and grips.

Jumps, hops, bounds and throws are scripts in seconds rather than phases.
`variations/flight.py` has the `Act` engine: plant and lift each foot, sink to
a hip height, `jump` for a given time in the air. The hips follow gravity and
take-off and landing heights come from the planted legs, so shoes meet the
floor, box or step when the script says. `plyo_jumps.py`, `plyo_bounds.py`
and `plyo_boxes.py` use it directly. `plyo_throws.py` adds a ball that leaves
and returns to the hands, `plyo_partner.py` a plain grey partner and
`plyo_push.py` hands that leave their surface. Their props are in
`plyo_props.py`.

`Frame.open_hands` lists the sides with straight fingers. It can differ from
one sample to the next, as in the plyo and clap pull-ups and the rope climb.
The players swap the hand between two samples without blending, so open it at
the first sample where the palm is clear of the bar and close it at the sample
where it grips. A flat hand needs about 5 cm. Palms on a medicine ball stay
open throughout. Check stills of both hands around each change.

Each module in `exercises/` sets `NAME` (the library key), optional
`VARIANT`, `FRAMES`, `ACTIVE` muscles and optional `LOOP = False` or
`WORKING_SIDE = 1` / `-1`. Its `animate(rig)` keys the pose and returns the attachments as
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

`grips.py` shares grip placement, fixed-elbow arcs for curls and triceps
extensions, bench seating, shrugs, front raises and hanging positions. Set
shoulder blade elevation before solving for either hand. Use `WORKING_SIDE` only for a movement
that keeps the same working side throughout. The viewer uses the sign
of the rest-pose X coordinate even if a hand crosses the centre line.

For a fixed higher view, set the exercise's angle in `export_webgl.ELEVATIONS`.
The exporter checks every sampled point through a full turn at that angle
and the standard angle. Use `export_webgl.AZIMUTHS` when a post or pad
blocks the default three-quarter view. Check the whole rep, including the
transition through the widest elbow position. Muscle view always returns
to the standard height.

Squats, lunges and step-ups share `squats_pose.py`. It balances the lifter
and load over the feet and rolls each shoe over its forefoot. Run
`python squats_check.py` to check foot slip, floor and equipment contact,
grip drift, joint speed and loop seams on the posed mesh. It exits with
a nonzero status if any measurement exceeds its limit.

Run `node tools/exercise-animation/check-leg-machines.mjs` from the repo root
for the seated machines. The [leg machines](leg-machines.md),
[presses](notes/presses.md), [grips](notes/grips.md), [cables](cables.md) and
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

## Motion track format (`.track`)

Inflate the zlib-wrapped DEFLATE stream and decode one UTF-8 JSON object.
Coordinates use the right-handed glTF frame with +Y up and the mannequin
facing +Z. Joint rest axes match the model axes.

| Field | JSON type | Meaning |
| --- | --- | --- |
| `version` | integer | `2` for skeletal tracks with fixed attachments, `3` for articulated fixtures or swivelling props, `4` when a hand opens or closes during the movement. The viewer also reads `1`. |
| `durationMs` | positive integer | Samples are 50 ms apart: `N * 50` for looping tracks, `(N - 1) * 50` when `loop` is `false`. If an MP4 exists for the same key, its duration must match. |
| `loop` | boolean (optional) | Defaults to `true`. `false` plays once and holds the last sample (e.g. `plank`). |
| `view` | 4-number array | `[x, y, z, half]`: orbit centre in metres and half-size of the square orthographic frustum, computed over all sampled poses with props. |
| `elevation` | number (optional) | Degrees above horizontal during the exercise. The standard camera rises 0.61 m over a horizontal distance of 4 m. |
| `azimuth` | number (optional) | Degrees from the front for the three-quarter preset. Defaults to 45° or 135° depending on the target and equipment. |
| `muscles` | sorted array of strings | Highlight drawable regions from the canonical entry. Use `[]` only if it has no drawable regions, including supporting muscles. The atlas stays neutral and the caption says “drag to rotate”. |
| `workingSide` | `-1` or `1` (optional) | Sign of the working side in model X. Highlights and side camera follow it. Omit for bilateral and alternating work. |
| `bilateral` | array of strings (optional) | Subset of muscles to light on both sides of a single-side movement. |
| `focus` | string (optional) | A more specific surface within a catalog region, currently `tibialis anterior` for toe raises. |
| `openHands` | array of sides (optional) | Hands that are open for the whole demo. Apply the shared GLB's open finger shape once when loading it. |
| `openSpans` | array of `[side, from, to]` (optional) | Version 4, instead of `openHands`. The hand on `side` is open from sample `from` until just before sample `to`, and closed otherwise. Each sample keeps its shape until the next, so there is no blending. Spans are sorted by side and time, and `to` is at most the sample count. |
| `fixtures` | array of objects (optional) | Tubes, boxes, balls, domes and rings. Endpoints may be fixed, joint-local or sampled. See `variations/fixtures.py` and `src/ui/exerciseFixtures.ts`. |
| `attachments` | array of objects | Each `{"prop": string, "joint"?: string, "offset": [x, y, z], "rotation"?: [x, y, z, w]}` places a prop from `rig.json`'s shared `props` table. With `joint`, `offset`/`rotation` are joint-local and follow the bone; without `joint`, it is a static scene prop in model space. Omit `rotation` when identity. |
| `root` | non-empty array of integer triples | Each `[x, y, z]` is an offset from the pelvis rest position in 0.1 mm units. Multiply by 0.0001 to get metres. |
| `rotations` | object keyed by joint name | Each value is an array of integer quaternions `[x, y, z, w]` in parent-local space, scaled by 32767 and kept in one hemisphere from sample to sample. Normalize each quaternion before sampling. |

Version 3 attachments can include `swivel`, one quaternion per sample, to
rotate a weight in a fixed grip. Independent fixture paths store integer
millimetres. A tube with intermediate `via` anchors follows a continuous
curve. Each ring of its mesh follows the previous tangent so horizontal
sections of a resistance band keep their thickness.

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
equipment `variant` and `preview` position, `track` and `trackBytes`. A demo with an empty `props`
list may still have equipment described by `fixtures` in its track.

Let `N = root.length`. Each included rotation channel has exactly `N` samples.
Interpolate translation linearly and rotations with shortest-arc SLERP.
Looping tracks wrap from sample `N - 1` to sample `0` without a duplicate
closing sample; `loop: false` tracks clamp at `N - 1`.

For moving equipment, see [conditioning authoring notes](CONDITIONING.md).
Independent parts use a single standard glTF animation inside their prop
GLB. Sample it at the same normalized phase as the motion track, including on
seek. Exactly 100% is phase zero for a loop and the final pose for a hold.

Bump `version` for any format change. Readers must support the previous
version for one release (v1 attachments omit `prop` and use the demo's first
prop) and reject unknown versions.

## Verification

Run `pnpm howto-status` from the project root for text, 3D and MP4 coverage.
Use `pnpm howto-status --all` to include every canonical key.

Run `pnpm test` for asset hashes, budgets, movement checks and coverage of the
shipped mesh by the muscle contours. The tests measure the upper traps on both
shoulders from front and back and check that adjacent strokes stay separate.
Squat checks measure the distance between the shaft and each shoulder and
hand. The chest must stay facing out when the arms cross. For the fixed
bar, the projected elbows have to stay between the uprights.
Run `pnpm exec playwright test e2e/howto.spec.ts` for offline replay,
context recovery and the full catalog sweep. Local runs save player
screenshots under `test-results`. CI keeps the same canvas checks and
skips saving the extra player screenshots. Both themes show
peak curl flexion and the deepest hinge at 50% of the cycle from the front,
three-quarter, side and back views; every other demo is shot at its key
pose (the backswing, one dead bug extension, the held plank). The shrug and
unilateral hammer curl also have pixel checks for their working muscles.
Every exercise checks for strong outlines touching the silhouette in the
three-quarter view. The shrug, seated dumbbell press, unweighted lateral
raise, front squat, thrusters and seated cable row repeat the check from
all four angles. The thruster test also resizes the paused viewer.
Check the standing muscle view for each targeted exercise. It freezes the
motion and hides the equipment and cable lines. Its presets use the target
muscles independently of the exercise camera. The **both** preset puts the
front and back side by side in the same WebGL context. Dismissing the view
restores the original pose and camera. The browser tests use
mobile Chromium emulation. Check scrolling, sustained playback and context
recovery on physical iOS and Android devices before rollout.
