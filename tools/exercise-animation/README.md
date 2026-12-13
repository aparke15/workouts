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
