# Exercise animation authoring

This directory builds the dumbbell curl and barbell Romanian deadlift studies offline after dependency installation.
The app build and test commands do not invoke Blender or Python.

## Reproduce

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
assets alone. Review obsolete hashes before committing the updated
manifest and assets.

After decimation, long edges crossing the elbow bend are split before
unwrapping and binding. Shoulder weights blend across the arm and trunk
UV charts, tapering toward the armpit. Hands and shoes stay rigid.
Each equipment GLB is centered at the grip or bar midpoint.
Positions use signed normalized shorts at two metres per unit, decoded in
the inverse bind matrices or prop node scale. Normals and weights occupy
one byte per component. The UV atlas uses signed normalized shorts with
0.5 subtracted from U to allow rear seam wrapping. The viewer restores this
offset and paints muscle paths at runtime. The web atlas compresses the lower
trunk contours above the leg chart boundary.

A version 1 track is UTF-8 JSON compressed with zlib DEFLATE. It uses glTF
axes and evenly spaced samples over `durationMs`, wrapping to sample zero.
`root` values are pelvis translation deltas in 0.1 mm units. `rotations` maps
joint names to local xyzw quaternions scaled by 32767. Omitted joints stay
at rest. Bone rest axes align with the model axes. Each entry in
`attachments` places an instance of the manifest prop at a joint-local
offset in metres. `muscles` names the highlighted groups from the body map.
The tracks share the existing 20 fps motion curves.

The viewer converts the 15 bone matrices to dual quaternions once per draw
and blends them in the vertex shader. Keep the mesh transform at identity
and animate rigid joints only. The shader removes the shared 2× position
scale before extracting rotations and restores it on positions only.
Weights are stored strongest first, with at most two joints per vertex.
Update the exporter, shader and asset tests together if those assumptions
change. Check joint folds against the Blender reference when adding movements.

From the project root, run `pnpm test` for asset hashes, budgets and track
checks. Run `pnpm exec playwright test e2e/howto.spec.ts` for offline replay,
context recovery and screenshots under `test-results`. Both themes show
peak curl flexion and the deepest hinge at 50% of the cycle from the front,
three-quarter, side and back views. Browser tests use mobile Chromium
emulation. Check scrolling, sustained playback and context recovery on
physical iOS devices before rollout.
