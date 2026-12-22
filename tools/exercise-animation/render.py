import argparse
import json
import shutil
import time
from pathlib import Path

import bpy
from mathutils import Vector

import atlas
import equipment
import figure
import materials
import presses_props
import pulls_props
import rig
from skin import Skin
from exercises import (bench_press, bulgarian_split_squat, dead_bug, goblet_squat,
                       kettlebell_swing, lat_pulldown, plank, push_up)
from exercises import (barbell_shrug, behind_the_back_barbell_shrug, bicep_curl, dead_hang,
                       dumbbell_reverse_curl, dumbbell_shrug, kettlebell_shrug, reverse_curl,
                       romanian_deadlift, scapular_pull_ups)
from exercises import (barbell_curl, barbell_front_raise, bodyweight_lateral_raise,
                       close_grip_barbell_curl, dumbbell_front_raise, dumbbell_shoulder_press,
                       glute_bridge, lateral_raise, overhead_press, seated_dumbbell_curl,
                       seated_dumbbell_lateral_raise, single_arm_hammer_curl)
from exercises import (back_squat, barbell_row, chin_up, deadlift, dumbbell_row, front_squat,
                       hammer_curl, overhead_tricep_extension, pull_up, rear_delt_fly)

# Show the collar and both loads from behind for shrugs. Leave the elbow
# path visible in front for curls and the bench step visible for the hang.
CAMERAS = {
    bicep_curl: (5.1, -5, 2.15),
    romanian_deadlift: (6, 4, 2.4),
    goblet_squat: (6, -2.8, 2.32),
    bench_press: (3.7, -6.1, 5.65),
    push_up: (6, -3.4, 1.35),
    bulgarian_split_squat: (-6, -2.15, 2.5),
    lat_pulldown: (4.8, 5.3, 2.25),
    kettlebell_swing: (6, 2.85, 2.35),
    dead_bug: (6, -3.5, 4.26),
    plank: (6, -2.28, 1.85),
    dumbbell_shrug: (3.7, 6, 2.28),
    barbell_shrug: (4.4, -6, 2.22),
    kettlebell_shrug: (3.6, 6, 2.18),
    behind_the_back_barbell_shrug: (4.4, 6, 2.22),
    scapular_pull_ups: (3.6, 6, 2.58),
    dead_hang: (3.6, -6, 2.58),
    reverse_curl: (4.5, -6, 2.18),
    dumbbell_reverse_curl: (5.3, -5, 2.18),
    barbell_curl: (4.0, -6, 2.48),
    close_grip_barbell_curl: (3.7, -6, 2.1),
    seated_dumbbell_curl: (5.3, -5, 2.32),
    single_arm_hammer_curl: (5.1, -5.2, 2.15),
    bodyweight_lateral_raise: (3.1, -6, 3.6),
    seated_dumbbell_lateral_raise: (3.1, -6, 3.45),
    dumbbell_front_raise: (5.8, -4, 2.38),
    barbell_front_raise: (5.4, -4, 2.25),
    lateral_raise: (3.1, -6, 3.6),
    overhead_press: (3.8, -6, 2.64),
    dumbbell_shoulder_press: (3.2, -6, 2.54),
    glute_bridge: (6, -1.6, 2.12),
    back_squat: (5.7, 3.6, 2.2),
    front_squat: (5.5, -4.1, 2.18),
    deadlift: (5.4, 3.7, 2.15),
    barbell_row: (5.2, 4.5, 3.5),
    dumbbell_row: (5.7, 3.2, 4.05),
    rear_delt_fly: (3.55, 5.6, 4.6),
    overhead_tricep_extension: (5.8, 3.45, 2.66),
    pull_up: (1.65, 6.2, 2.51),
    chin_up: (2.55, 6.4, 2.3),
    hammer_curl: (4.85, -5.2, 2.18),
}
# Orthographic height and aim for movements that leave the standing frame.
FRAMING = {
    goblet_squat: (2.11, (0, -0.04, 0.875)),
    bench_press: (2.30, (0, -0.01, 0.59)),
    push_up: (1.94, (0, -0.215, 0.39)),
    bulgarian_split_squat: (2.02, (0, 0.175, 0.81)),
    lat_pulldown: (2.21, (0, -0.045, 0.96)),
    kettlebell_swing: (2.08, (0, -0.27, 0.856)),
    dead_bug: (2.44, (0, -0.08, 0.478)),
    plank: (2.15, (0, -0.225, 0.405)),
    dead_hang: (2.82, (0, 0, 1.21)),
    scapular_pull_ups: (2.82, (0, 0, 1.16)),
    seated_dumbbell_curl: (1.95, (0, 0.085, 0.74)),
    seated_dumbbell_lateral_raise: (2.04, (0, -0.06, 0.66)),
    overhead_press: (2.68, (0, 0, 1.2)),
    dumbbell_shoulder_press: (2.35, (0, 0, 0.93)),
    glute_bridge: (1.78, (0, -0.28, 0.3)),
    dumbbell_front_raise: (2.12, (0, -0.30, 0.94)),
    barbell_front_raise: (2.12, (0, -0.39, 0.95)),
    reverse_curl: (2.15, (0, -0.26, 0.93)),
    barbell_curl: (2.17, (0, -0.24, 0.95)),
    behind_the_back_barbell_shrug: (2.12, (0, 0.12, 0.93)),
    close_grip_barbell_curl: (2.14, (0, -0.25, 0.92)),
    back_squat: (2.04, (0.016, -0.025, 0.897)),
    front_squat: (2.08, (-0.061, -0.081, 0.902)),
    deadlift: (2.11, (0.052, -0.065, 0.87)),
    barbell_row: (1.55, (0.084, 0.006, 0.723)),
    dumbbell_row: (1.72, (0.122, -0.029, 0.709)),
    rear_delt_fly: (2, (0.208, -0.063, 0.794)),
    overhead_tricep_extension: (2.53, (-0.089, 0.034, 1.128)),
    pull_up: (2.98, (-0.043, -0.07, 1.221)),
    chin_up: (2.99, (-0.057, -0.052, 1.247)),
    hammer_curl: (2.04, (-0.085, -0.079, 0.899)),
}
clips = {module.NAME: module for module in CAMERAS}
parser = argparse.ArgumentParser()
parser.add_argument("directory", type=Path)
select = parser.add_mutually_exclusive_group()
select.add_argument("--exercise", choices=clips, default=bicep_curl.NAME)
select.add_argument("--rdl", action="store_true")
parser.add_argument("frames", type=int, nargs="*")
args = parser.parse_intermixed_args()
exercise = romanian_deadlift if args.rdl else clips[args.exercise]
rdl = exercise is romanian_deadlift
loop = getattr(exercise, "LOOP", True)

start = time.monotonic()
directory = args.directory.resolve()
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
# A hold keys its terminal sample at the end of the last video frame.
scene.frame_end = exercise.FRAMES if loop else exercise.FRAMES - 1
texture = atlas.paint(directory, exercise.ACTIVE)
body = figure.mannequin(materials.matte("Body", None, texture))
if hasattr(exercise, "WORKING_SIDE"):
    neutral = atlas.paint(directory, set(), "neutral.png")
    body.data.materials.append(materials.matte("Resting side", None, neutral))
    for face in body.data.polygons:
        if face.center.x * exercise.WORKING_SIDE < 0:
            face.material_index = 1
skeleton = rig.bind(body)
bpy.context.view_layer.update()
equipment.equip(skeleton)
attachments = exercise.animate(skeleton)
# Placements are expressed in the joint's rest frame. In particular, the
# offset of a level bar reverses when the carrier pronates its hand.
skeleton.data.pose_position = "REST"
bpy.context.view_layer.update()
builders = {**equipment.PROPS, **presses_props.PROPS, "pull-up-bar": pulls_props.pull_up_bar}
for prop, joint, placement in attachments:
    parts = equipment.free_weight(prop) if prop in ("barbell", "dumbbell") else builders[prop]()
    for part in parts:
        world = placement @ part.matrix_world
        if joint:
            equipment.attach(part, skeleton, joint, world)
        else:
            part.matrix_world = world
skeleton.data.pose_position = "POSE"
# Blender's preserve-volume modifier lacks the viewer's bend limit. Use the
# same rest mesh and keyed bone transforms as the WebGL exporter for stills.
surface = Skin(skeleton)
body.modifiers["Skin"].show_render = False
body.modifiers["Skin"].show_viewport = False
scene.frame_set(1)
if any(prop == "pull-up-bar" for prop, _, _ in attachments):
    contacts = [(side * 0.64, 0.09, 0.125, 0.66) for side in (-1, 1)]
elif exercise is dead_bug:
    contacts = [(0, -0.08, 0.36, 0.55), (0, 0.39, 0.14, 0.17)]
elif exercise in (plank, push_up):
    contacts = [(side * 0.15, exercise.TOES, 0.105, 0.12) for side in (-1, 1)]
    for side in (-1, 1):
        wrist = skeleton.pose.bones[f"hand{side}"].head
        contacts.append((wrist.x, wrist.y + 0.08, 0.13, 0.29) if exercise is plank
                        else (wrist.x, wrist.y, 0.125, 0.13))
elif exercise is bulgarian_split_squat:
    foot = bulgarian_split_squat.FRONT_ANKLE
    contacts = [(foot.x, foot.y - 0.05, 0.125, 0.25), (0, attachments[0][2].translation.y, 0.72, 0.23)]
elif exercise is dumbbell_row:
    foot = skeleton.pose.bones["foot1"].head
    x, y, _ = dumbbell_row.BENCH
    contacts = [(foot.x, foot.y - 0.05, 0.125, 0.25), (x, y, 0.27, 0.73)]
else:
    contacts = [(skeleton.pose.bones[f"foot{side}"].head.x, skeleton.pose.bones[f"foot{side}"].head.y - 0.05,
                 0.125, 0.25) for side in (-1, 1)]
    if exercise is glute_bridge:
        contacts += [(0, 0.06, 0.37, 0.37), (0, 0.30, 0.13, 0.16)]
    if exercise in (seated_dumbbell_curl, seated_dumbbell_lateral_raise, dumbbell_shoulder_press):
        contacts += [(0, 0.26, 0.28, 0.72)]
    if exercise is bench_press:
        contacts += [(0, end * 0.42, 0.32, 0.19) for end in (-1, 1)]
    if exercise is lat_pulldown:
        contacts += [(0, -0.2, 0.19, 0.61)]
materials.studio(contacts)
camera = bpy.data.cameras.new("Portrait")
camera.type = "ORTHO"
camera.ortho_scale, aim = FRAMING.get(exercise, (2.09, (0, -0.058, 0.91)))
target = Vector(aim)
scene.camera = bpy.data.objects.new("Camera", camera)
scene.collection.objects.link(scene.camera)

# The floor hides the abs for the entire plank. Render the same unposed
# surface for a small front view, before the first pose updates the mesh.
if exercise is plank:
    height = camera.ortho_scale
    camera.ortho_scale = 0.69
    scene.camera.location = (0, -3, 1.218)
    scene.camera.rotation_euler = Vector((0, 1, 0)).to_track_quat("-Z", "Y").to_euler()
    scene.render.filepath = str(directory / "raw-target.png")
    bpy.ops.render.render(write_still=True)
    camera.ortho_scale = height


def render(frame, filename, position):
    scene.frame_set(frame)
    bones = {b.name: b.matrix @ b.bone.matrix_local.inverted() for b in skeleton.pose.bones}
    body.data.vertices.foreach_set("co", surface.transformed(bones).astype("float32").ravel())
    body.data.update()
    scene.camera.location = position
    scene.camera.rotation_euler = (
        (target - Vector(position))
        .to_track_quat("-Z", "Y")
        .to_euler()
    )
    scene.render.filepath = str(directory / filename)
    bpy.ops.render.render(write_still=True)


# The cosine hinge retraces its descent exactly. The curl has asymmetric timing.
last = scene.frame_end // 2 + 1 if rdl else scene.frame_end
for frame in args.frames or range(1, last + 1):
    render(frame, f"raw-{frame:03}.png", CAMERAS[exercise])
if rdl and not args.frames:
    for frame in range(last + 1, scene.frame_end + 1):
        source = scene.frame_end + 2 - frame
        shutil.copyfile(
            directory / f"raw-{source:03}.png", directory / f"raw-{frame:03}.png"
        )
render(scene.frame_end // 2 + 1, "raw-side.png", (6, -1.5, 1.8))
if not args.frames:
    metadata = dict(name=exercise.NAME, frames=scene.frame_end, loop=loop)
    (directory / "render.json").write_text(json.dumps(metadata), encoding="utf-8")
print("Render seconds", time.monotonic() - start, flush=True)
