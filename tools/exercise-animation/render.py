import shutil
import sys
import time
from pathlib import Path

import bpy
from mathutils import Vector

import atlas
import equipment
import figure
import materials
import rig
from exercises import bicep_curl, romanian_deadlift

rdl = "--rdl" in sys.argv
exercise = romanian_deadlift if rdl else bicep_curl

start = time.monotonic()
directory = Path(sys.argv[1]).resolve()
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.render.use_persistent_data = True
scene.cycles.samples = 6
scene.cycles.use_animated_seed = False
scene.cycles.use_denoising = False
scene.cycles.max_bounces = 0
scene.render.resolution_x = scene.render.resolution_y = 960
scene.render.resolution_percentage = 100
scene.render.image_settings.color_mode = "RGB"
scene.view_settings.view_transform = "Standard"
scene.render.fps = 20
scene.frame_end = exercise.FRAMES
texture = atlas.paint(directory, exercise.ACTIVE)
body = figure.mannequin(materials.matte("Body", None, texture))
skeleton = rig.bind(body)
bpy.context.view_layer.update()
equipment.equip(skeleton, barbell=rdl)
exercise.animate(skeleton)
materials.studio()
camera = bpy.data.cameras.new("Portrait")
camera.type = "ORTHO"
camera.ortho_scale = 2.09
scene.camera = bpy.data.objects.new("Camera", camera)
scene.collection.objects.link(scene.camera)


def render(frame, filename, position):
    scene.frame_set(frame)
    scene.camera.location = position
    scene.camera.rotation_euler = (
        (Vector((0, -0.058, 0.91)) - Vector(position))
        .to_track_quat("-Z", "Y")
        .to_euler()
    )
    scene.render.filepath = str(directory / filename)
    bpy.ops.render.render(write_still=True)


requested = [int(value) for value in sys.argv[2:] if value != "--rdl"]
# The cosine hinge retraces its descent exactly. The curl has asymmetric timing.
last = scene.frame_end // 2 + 1 if rdl else scene.frame_end
for frame in requested or range(1, last + 1):
    render(frame, f"raw-{frame:03}.png", (6, 4, 2.4) if rdl else (5.1, -5, 2.15))
if rdl and not requested:
    for frame in range(last + 1, scene.frame_end + 1):
        source = scene.frame_end + 2 - frame
        shutil.copyfile(
            directory / f"raw-{source:03}.png", directory / f"raw-{frame:03}.png"
        )
render(37, "raw-side.png", (6, -1.5, 1.8))
print("Render seconds", time.monotonic() - start, flush=True)
