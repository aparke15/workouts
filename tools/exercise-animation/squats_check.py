"""Contact checks for the squat, lunge and step-up batch, measured on the posed rig.

Run `python squats_check.py [library key ...]`. Nothing is written. Each line
reports millimetres unless it says otherwise, and a failed limit exits with 1.

slip      shoe points in contact on two neighbouring samples must not slide
sink      how far shoes or skin dip below the floor or into the bench
grip      distance between each fist's centre and the handle it holds
bite      how far skin enters a prop, split by body region, or the bench pad
step      largest joint turn between samples in degrees, and at the loop seam
"""

import sys

import bpy
import numpy as np
from mathutils import Vector

import equipment
import figure
import rig
from exercises.squats_batch import SQUATS
from export_webgl import rest_points

LIMITS = dict(slip=1.5, sink=3.0, grip=14.0, head=-12.0, bite=9.0, step=22.0, seam=1.35)
# A jump straightens the knees at up to about 800 degrees a second.
FAST = {"jump squats": 42.0}
TOUCH = 0.003
BENCH_TOP = 0.44
# Prop solids along the local X axis: (half start, half end, radius).
DUMBBELL = [(0, 0.079, 0.016), (0.084, 0.138, 0.074)]
BARBELL = [(0, 0.62, 0.015), (0.629, 0.744, 0.205)]


def cylinder_gap(points, parts):
    """Signed distance (m) to coaxial cylinders about X. Negative is inside."""
    best = np.full(len(points), np.inf)
    along, radial = np.abs(points[:, 0]), np.hypot(points[:, 1], points[:, 2])
    for start, end, radius in parts:
        side = np.maximum(start - along, along - end) if start else along - end
        out = radial - radius
        gap = np.where((side < 0) & (out < 0), np.maximum(side, out),
                       np.hypot(np.maximum(side, 0), np.maximum(out, 0)))
        best = np.minimum(best, gap)
    return best


def posed(matrix, points):
    m = np.array(matrix)
    return points @ m[:3, :3].T + m[:3, 3]


def regions(body):
    """Split the rest skin by its strongest bone."""
    names = [group.name for group in body.vertex_groups]
    owner = np.array([names[max(v.groups, key=lambda g: g.weight).group] for v in body.data.vertices])
    return {key: np.array([o.rstrip("-1") == key for o in owner])
            for key in ("head", "spine", "pelvis", "arm", "forearm", "thigh", "shin")}


def check(skeleton, body, shoes, areas, exercise):
    attachments = exercise.animate(skeleton)
    loop = getattr(exercise, "LOOP", True)
    count = exercise.FRAMES
    hinge = {}
    bench = next((m for prop, _, m in attachments if prop == "bench"), None)
    slip, sink, grip, steps = 0.0, 0.0, 0.0, []
    bites = {}
    previous, turns = {}, []
    roots = []
    air = []
    for frame in range(1, count + 1):
        bpy.context.scene.frame_set(frame)
        bones = {b.name: b.matrix @ b.bone.matrix_local.inverted() for b in skeleton.pose.bones}
        evaluated = body.evaluated_get(bpy.context.evaluated_depsgraph_get())
        data = evaluated.to_mesh()
        skin = np.empty(len(data.vertices) * 3)
        data.vertices.foreach_get("co", skin)
        evaluated.to_mesh_clear()
        skin = skin.reshape(-1, 3)
        roots.append(bones["pelvis"].translation.copy())
        sink = max(sink, -skin[:, 2].min())
        if bench:
            # The pad is a box, 0.28 m deep and 1.16 m long.
            near = np.abs(posed(bench.inverted(), skin) - (0, 0, BENCH_TOP - 0.035)) - (0.14, 0.58, 0.035)
            pad = np.where((near < 0).all(axis=1), near.max(axis=1), np.linalg.norm(np.maximum(near, 0), axis=1))
            if pad.min() < bites.get("bench", (np.inf,))[0]:
                bites["bench"] = (pad.min(), frame)
        lows = []
        for side in (-1, 1):
            shoe = posed(bones[f"foot{side}"], shoes[f"foot{side}"])
            height = shoe[:, 2].copy()
            if bench:
                local = posed(bench.inverted(), shoe)
                over = (np.abs(local[:, 0]) < 0.14) & (np.abs(local[:, 1]) < 0.58) & (local[:, 2] > 0.36)
                height[over] -= BENCH_TOP
            sink = max(sink, -height.min())
            lows.append(shoe[:, 2].min())
            touching = height < TOUCH
            if side in previous:
                old, was = previous[side]
                both = touching & was
                if both.any():
                    moved = np.linalg.norm((shoe - old)[both][:, :2], axis=1).max()
                    if moved > slip:
                        slip, hinge["slip"] = moved, frame
            previous[side] = (shoe, touching)
        air.append(min(lows))
        for prop, joint, placement in attachments:
            if prop not in ("dumbbell", "barbell"):
                continue
            world = bones[joint] @ placement
            inverse = world.inverted()
            parts = DUMBBELL if prop == "dumbbell" else BARBELL
            gap = cylinder_gap(posed(inverse, skin), parts)
            for key, mask in areas.items():
                if prop == "dumbbell" and key == "forearm":
                    mask = mask & (np.abs(posed(inverse, skin)[:, 0]) > 0.06)
                if gap[mask].min() < bites.get(key, (np.inf,))[0]:
                    bites[key] = (gap[mask].min(), frame)
            # Crossed arms rest on the bar rather than grip it.
            if exercise.NAME == "front squat":
                continue
            sides = (-1, 1) if prop == "barbell" else (int(joint[4:]),)
            for side in sides:
                fist = bones[f"hand{side}"] @ equipment.handle(skeleton, side)
                handle = inverse @ fist
                grip = max(grip, Vector((0, handle.y, handle.z)).length)
        turns.append({b.name: b.matrix_basis.to_quaternion() for b in skeleton.pose.bones})
    pairs = list(zip(turns, turns[1:]))

    def turn(a, b):
        return max((np.degrees(a[n].rotation_difference(b[n]).angle), n) for n in a)

    angles = [turn(a, b) for a, b in pairs]
    worst = max(angles)
    report = dict(slip=slip * 1000, sink=sink * 1000, grip=grip * 1000, step=worst[0])
    if loop:
        # The closing step should look like the steps either side of it.
        near = max(angles[0][0], angles[-1][0], 1.0)
        report["seam"] = turn(turns[-1], turns[0])[0] / near
    nearest = {key: (round(gap * 1000, 1), frame) for key, (gap, frame) in bites.items()}
    limits = dict(LIMITS, step=FAST.get(exercise.NAME, LIMITS["step"]))
    failed = [k for k, v in report.items() if v > limits[k]]
    for key, (gap, _) in nearest.items():
        if -gap > (LIMITS["head"] if key == "head" else LIMITS["bite"]):
            failed.append(f"{key} bite")
    print(f"{exercise.NAME:22}", {k: round(float(v), 2) for k, v in report.items()},
          "joint", worst[1], "at", angles.index(worst) + 1, hinge)
    print(" " * 22, "prop gaps", {k: tuple(map(float, v)) for k, v in nearest.items()})
    print(" " * 22, "air", round(max(air) * 1000), "mm for", sum(a > TOUCH for a in air), "samples",
          "FAILED " + ", ".join(failed) if failed else "ok")
    skeleton.animation_data_clear()
    for bone in skeleton.pose.bones:
        bone.matrix_basis.identity()
    return not failed


def main():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    body = figure.mannequin(bpy.data.materials.new("Body"), triangles=7600)
    skeleton = rig.bind(body)
    equipment.equip(skeleton, web=True)
    bpy.context.view_layer.update()
    # rest_points answers in glTF axes. Turn them back to Blender's.
    shoes = {name: np.stack([p[:, 0], -p[:, 2], p[:, 1]], axis=1) for name, p in rest_points(
        [o for o in bpy.context.scene.objects if o.parent_bone.startswith("foot")]).items()}
    wanted = [e for e in SQUATS if not sys.argv[1:] or e.NAME in sys.argv[1:]]
    results = [check(skeleton, body, shoes, regions(body), exercise) for exercise in wanted]
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
