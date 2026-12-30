"""Generate self-contained KHR_mesh_quantization GLBs and zlib JSON motion tracks."""

import argparse
import hashlib
import json
import re
import struct
import time
import zlib
from pathlib import Path

import bpy
import numpy as np
from mathutils import Matrix, Vector

import equipment
import figure
import hips_props
import leg_machines_props
import presses_props
import pulls_props
import plyo_props
import cables_props
import conditioning_props
import rig
from skin import Skin
from variations import Movement, catalog
from variations.fixtures import append_rotation, encode_parts
from exercises import (bench_press, bicep_curl, bulgarian_split_squat, dead_bug, goblet_squat,
                       kettlebell_swing, lat_pulldown, plank, push_up, romanian_deadlift)
from exercises.squats_batch import SQUATS
from exercises import calf_raise, deadlift, glute_bridge, glute_hyperextension, hip_thrust
from exercises import abduction_machine, adduction_machine, leg_curl, leg_extension, leg_press
from exercises import (chest_fly, dip, dumbbell_bench_press, dumbbell_shoulder_press,
                       incline_dumbbell_press, overhead_press, skull_crusher)
from exercises import (barbell_row, chin_up, dumbbell_row, hammer_curl, hanging_leg_raise,
                       pull_up, pull_up_negatives)
from exercises import (burpees, crunches, high_plank_shoulder_taps, hollow_body_hold,
                       mountain_climbers, russian_twists, side_plank)
from exercises import (cable_crunch, face_pull, lateral_raise, overhead_tricep_extension,
                       rear_delt_fly, seated_cable_row, tricep_pushdown)
from exercises import (jumping_jacks, high_knees, jump_rope, treadmill, stationary_bike,
                       rowing_machine, stair_climber, elliptical)
from exercises import (barbell_shrug, behind_the_back_barbell_shrug, dead_hang, dumbbell_reverse_curl,
                       dumbbell_shrug, kettlebell_shrug, reverse_curl, scapular_pull_ups)
from exercises import (barbell_curl, barbell_front_raise, bodyweight_lateral_raise,
                       close_grip_barbell_curl, dumbbell_front_raise, seated_dumbbell_curl,
                       seated_dumbbell_lateral_raise, single_arm_hammer_curl)

ROOT = Path(__file__).resolve().parents[2]
MEDIA = ROOT / "public/exercise-media"
UP = Matrix.Rotation(-np.pi / 2, 3, "X")  # glTF Y up, front +Z
ZERO = Vector((0, 0, 0))
EXERCISES = [bicep_curl, romanian_deadlift, goblet_squat, bench_press, push_up,
             bulgarian_split_squat, lat_pulldown, kettlebell_swing, dead_bug, plank]
EXERCISES += SQUATS
EXERCISES += [deadlift, hip_thrust, glute_bridge, glute_hyperextension, calf_raise]
EXERCISES += [leg_press, leg_extension, leg_curl, abduction_machine, adduction_machine]
EXERCISES += [dumbbell_bench_press, incline_dumbbell_press, chest_fly, dip, overhead_press,
              dumbbell_shoulder_press, skull_crusher]
EXERCISES += [pull_up, chin_up, pull_up_negatives, hanging_leg_raise, barbell_row,
              dumbbell_row, hammer_curl]
EXERCISES += [side_plank, hollow_body_hold, crunches, russian_twists, mountain_climbers,
              high_plank_shoulder_taps, burpees]
EXERCISES += [seated_cable_row, face_pull, tricep_pushdown, cable_crunch,
              lateral_raise, rear_delt_fly, overhead_tricep_extension]
EXERCISES += [jumping_jacks, high_knees, jump_rope, treadmill, stationary_bike,
              rowing_machine, stair_climber, elliptical]
EXERCISES += [dumbbell_shrug, barbell_shrug, kettlebell_shrug, behind_the_back_barbell_shrug,
              scapular_pull_ups, dead_hang, reverse_curl, dumbbell_reverse_curl]
EXERCISES += [barbell_curl, close_grip_barbell_curl, seated_dumbbell_curl, single_arm_hammer_curl,
              bodyweight_lateral_raise, seated_dumbbell_lateral_raise, dumbbell_front_raise, barbell_front_raise]
# Degrees above horizontal. See over the bar and pads on reclined exercises
# and over the lifting arm on raises. Each orbit stays level during playback.
ELEVATIONS = {
    bench_press: 31, dumbbell_bench_press: 31, chest_fly: 31, incline_dumbbell_press: 19, skull_crusher: 20,
    dead_bug: 29, hollow_body_hold: 21, crunches: 23, russian_twists: 18,
    leg_extension: 21, adduction_machine: 26, abduction_machine: 26,
    bodyweight_lateral_raise: 22, seated_dumbbell_lateral_raise: 22, lateral_raise: 22,
    dumbbell_front_raise: 17, barbell_front_raise: 17,
    barbell_row: 20, dumbbell_row: 24, rear_delt_fly: 27,
    treadmill: 13, elliptical: 14,
}
# Keep both elbows inside the uprights throughout the default view. The
# wider overhand grip needs more space at the top of the pull than a chin-up.
AZIMUTHS = {
    pull_up: 164, pull_up_negatives: 164, chin_up: 158, scapular_pull_ups: 150,
    dead_hang: 30, hanging_leg_raise: 28, treadmill: 58, elliptical: 53,
}
PROPS = ({"dumbbell": lambda: equipment.free_weight("dumbbell", web=True),
          "barbell": lambda: equipment.free_weight("barbell", web=True)}
         | equipment.PROPS | hips_props.PROPS | leg_machines_props.PROPS
         | presses_props.PROPS | {"pull-up-bar": pulls_props.pull_up_bar} | cables_props.PROPS
         | plyo_props.PROPS)


def encode(value):
    return json.dumps(value, separators=(",", ":")).encode()


def save(name, ext, data):
    digest = hashlib.sha256(data).hexdigest()[:16]
    filename = f"{name}.{digest}.{ext}"
    (MEDIA / filename).write_bytes(data)
    print(filename, len(data), "bytes")
    return filename, len(data)


class Glb:
    """One indexed mesh. Two metres per SNORM unit, decoded by skin or node."""

    def __init__(self):
        self.binary = bytearray()
        self.views = []
        self.accessors = []
        self.nodes = []
        self.doc = dict(asset={"version": "2.0"}, scene=0, scenes=[dict(nodes=[])],
                        nodes=self.nodes, bufferViews=self.views, accessors=self.accessors,
                        extensionsRequired=["KHR_mesh_quantization"],
                        extensionsUsed=["KHR_mesh_quantization"])

    def buffer(self, values, dtype, kind, normalized=False, bounds=False):
        data = np.asarray(values, dtype=dtype)
        view = dict(buffer=0, byteOffset=len(self.binary))
        if dtype != "<f4":  # Neither inverse binds nor animation samples are vertex attributes.
            view["target"] = 34963 if kind == "SCALAR" else 34962
        # glTF vertex elements start on four-byte boundaries.
        if kind == "VEC3" and dtype != "<f4":
            if bounds:
                limits = dict(min=data.min(axis=0).tolist(), max=data.max(axis=0).tolist())
            data = np.pad(data, ((0, 0), (0, 1)))
            view["byteStride"] = data.strides[0]
        self.binary.extend(data.tobytes())
        view["byteLength"] = data.nbytes
        self.binary.extend(bytes(-len(self.binary) % 4))
        component = {"b": 5120, "B": 5121, "<i2": 5122, "<u2": 5123, "<f4": 5126}[dtype]
        accessor = dict(bufferView=len(self.views), count=len(data), type=kind,
                        componentType=component, normalized=normalized)
        if bounds:
            accessor.update(limits)
        self.views.append(view)
        self.accessors.append(accessor)
        return len(self.accessors) - 1

    def sparse_view(self, array):
        # Sparse morph data is tightly packed with no vertex or index target.
        index = len(self.views)
        self.views.append(dict(buffer=0, byteOffset=len(self.binary), byteLength=array.nbytes))
        self.binary.extend(array.tobytes())
        self.binary.extend(bytes(-len(self.binary) % 4))
        return index

    def hand_targets(self, vertices, changes):
        """Store only changed vertices. Neither hand needs a duplicate mesh."""
        mesh = self.doc["meshes"][0]
        mesh["extras"] = {"targetNames": ["openLeft", "openRight"]}
        targets = mesh["primitives"][0]["targets"] = []
        for side in (-1, 1):
            changed = changes[side]
            ids = [i for i, v in enumerate(vertices) if v in changed]
            assert 250 < len(ids) < 1000
            locations = self.sparse_view(np.array(ids, dtype="<u2"))
            target = {}
            for k, label, factor in [(0, "POSITION", 32767), (1, "NORMAL", 127)]:
                delta = np.array([[b - a for a, b in zip(vertices[i][k], changed[vertices[i]][k])]
                                  for i in ids], dtype="<f4") / factor
                target[label] = len(self.accessors)
                replacements = dict(count=len(ids), indices=dict(bufferView=locations, componentType=5123),
                                    values=dict(bufferView=self.sparse_view(delta)))
                accessor = dict(count=len(vertices), componentType=5126, type="VEC3", sparse=replacements)
                if k == 0:
                    accessor.update(min=delta.min(axis=0).clip(max=0).tolist(),
                                    max=delta.max(axis=0).clip(min=0).tolist())
                self.accessors.append(accessor)
            targets.append(target)

    def build(self, name, vertices, indices, bones=None, hands=None):
        assert len(vertices) < 65536
        print(name, len(indices) // 3, "triangles,", len(vertices), "vertices")
        pos, normal, uv, joints, weights, color = zip(*vertices)
        attrs = dict(POSITION=self.buffer(pos, "<i2", "VEC3", True, True),
                     NORMAL=self.buffer(normal, "b", "VEC3", True))
        node = dict(name=name, mesh=0)
        roots = self.doc["scenes"][0]["nodes"]
        if bones:
            attrs.update(TEXCOORD_0=self.buffer(uv, "<i2", "VEC2", True),
                         JOINTS_0=self.buffer(joints, "B", "VEC4"),
                         WEIGHTS_0=self.buffer(weights, "B", "VEC4", True))
            inverse = []
            for bone in bones:
                parent = bone.parent.head_local if bone.parent else ZERO
                joint = dict(name=bone.name, translation=list(UP @ (bone.head_local - parent)))
                if bone.children:
                    joint["children"] = [bones.find(child.name) for child in bone.children]
                self.nodes.append(joint)
                bind = Matrix.Translation(-(UP @ bone.head_local)) @ Matrix.Scale(2, 4)
                inverse.append([v for column in bind.col for v in column])
            self.doc["skins"] = [dict(joints=list(range(len(bones))),
                                      inverseBindMatrices=self.buffer(inverse, "<f4", "MAT4"))]
            node["skin"] = 0
            roots.append(0)
        else:
            attrs["COLOR_0"] = self.buffer(color, "B", "VEC4", True)
            node["scale"] = [2] * 3
        roots.append(len(self.nodes))
        self.nodes.append(node)
        self.doc["meshes"] = [dict(primitives=[dict(attributes=attrs,
                                                    indices=self.buffer(indices, "<u2", "SCALAR"))])]
        if hands:
            self.hand_targets(vertices, hands)
        return self.finish()

    def finish(self):
        self.doc["buffers"] = [dict(byteLength=len(self.binary))]
        header = encode(self.doc)
        header += b" " * (-len(header) % 4)
        return (struct.pack("<4s4I", b"glTF", 2, 28 + len(header) + len(self.binary),
                            len(header), 0x4E4F534A) + header
                + struct.pack("<I4s", len(self.binary), b"BIN\0") + self.binary)


def quantize(values, factor):
    return tuple(round(v * factor) for v in values)


def mesh(objects, bones=None, opened=None, changes=None):
    vertices, indices = {}, []
    graph = bpy.context.evaluated_depsgraph_get()
    for obj in objects:
        body = obj.name == "Athlete"
        evaluated = obj.evaluated_get(graph)
        data = obj.data if body else evaluated.to_mesh()
        transform = evaluated.matrix_world
        other = opened.get(obj) if opened else None
        if other:
            alternate = other.evaluated_get(graph)
            target = alternate.to_mesh()
            assert len(data.loops) == len(target.loops) and obj.parent_bone == other.parent_bone
            rotate = UP @ alternate.matrix_world.to_3x3().inverted().transposed()
        normal_matrix = UP @ transform.to_3x3().inverted().transposed()
        metal = obj.active_material.name.startswith("Brushed")
        color = (210, 210, 210, 255) if metal else (65, 65, 65, 255)
        faces = []
        # Copy the triangles before touching normals. Computing those on demand can
        # rebuild the mesh's runtime caches under a live loop_triangles iterator.
        triangles = [tuple(tri.loops) for tri in data.loop_triangles]
        for loops in triangles:
            corners = []
            for i in loops:
                v = data.vertices[data.loops[i].vertex_index]
                pos = quantize(UP @ (transform @ v.co), 32767 / 2)
                normal = v.normal if body else data.corner_normals[i].vector
                normal = quantize((normal_matrix @ normal).normalized(), 127)
                uv = (0, 0)
                influences = []
                if body:
                    u, t = data.uv_layers.active.data[i].uv
                    uv = quantize((u - 0.5, 1 - t), 32767)
                    influences = [(bones.find(obj.vertex_groups[g.group].name), g.weight)
                                  for g in v.groups if g.weight > 0]
                elif bones:
                    influences = [(bones.find(obj.parent_bone), 1)]
                if bones:
                    # The viewer blends one adjacent bone pair per vertex.
                    assert 1 <= len(influences) <= 2
                    assert abs(sum(w for _, w in influences) - 1) < 1e-5
                    influences.sort(key=lambda pair: -pair[1])
                influences += [(0, 0)] * (4 - len(influences))
                joints, weights = zip(*influences)
                weights = list(quantize(weights, 255))
                if bones:
                    weights[weights.index(max(weights))] += 255 - sum(weights)
                joints = tuple(j if w else 0 for j, w in zip(joints, weights))
                key = (pos, normal, uv, joints, tuple(weights), color)
                if other:
                    # Both versions of each finger have identical ring topology.
                    # The cap triangulation varies. Match by vertex, before sorting.
                    point = alternate.matrix_world @ target.vertices[v.index].co
                    turned = rotate @ target.vertices[v.index].normal
                    changes[int(obj.parent_bone[4:])][key] = (quantize(UP @ point, 32767 / 2),
                                                              quantize(turned.normalized(), 127))
                elif body and changes and v.co.z < 0.874 and bones[joints[0]].name.startswith("hand"):
                    # Flatten the palm at the base of the extended fingers. The
                    # inverse transpose of the shear keeps its shading continuous.
                    u = min(1, (0.874 - v.co.z) / 0.076)
                    point = v.co - Vector((0, 0.039 * u * u * (3 - 2 * u), 0))
                    turned = v.normal.copy()
                    turned.z -= turned.y * 0.039 * 6 * u * (1 - u) / 0.076
                    changes[1 if v.co.x > 0 else -1][key] = (quantize(UP @ point, 32767 / 2),
                                                             quantize(UP @ turned.normalized(), 127))
                corners.append(key)
            # Blender may vary the face order on generated primitives. Preserve winding.
            a, b, c = corners
            faces.append(min((a, b, c), (b, c, a), (c, a, b)))
        if not body:
            faces.sort()
        indices.extend(vertices.setdefault(k, len(vertices)) for face in faces for k in face)
        if not body:
            evaluated.to_mesh_clear()
        if other:
            alternate.to_mesh_clear()
    return list(vertices), indices


def local(vertices):
    """Prop vertex positions in glTF metres, relative to the prop origin."""
    return np.array([v[0] for v in vertices], dtype=float) * (2 / 32767)


def gltf(matrix):
    """A Blender armature-space transform in glTF axes."""
    up = UP.to_4x4()
    return up @ matrix @ up.transposed()


def apply(matrix, points):
    m = np.array(matrix)
    return points @ m[:3, :3].T + m[:3, 3]


def quaternion(matrix):
    q = matrix.to_quaternion()
    return [round(v, 6) for v in (q.x, q.y, q.z, q.w)]


def hand_shapes(frames):
    """The hands open throughout, or `[side, first sample, sample after the last]` if any hand changes."""
    assert all(set(sides) <= {-1, 1} for sides in frames)
    if all(sides == frames[0] for sides in frames):
        return frames[0], []
    spans = []
    for side in (-1, 1):
        for i, sides in enumerate(frames):
            if side not in sides:
                continue
            if spans and spans[-1][0] == side and spans[-1][2] == i:
                spans[-1][2] = i + 1
            else:
                spans.append([side, i, i + 1])
    return (), spans


def track(skeleton, surface, exercise, props, rigid, opened=None):
    """Sample the keyed motion, place the props and frame the whole movement."""
    bones = skeleton.data.bones
    frames = []
    fixtures = []
    swivels = {}
    open_hands, open_spans = (), []
    if isinstance(exercise, Movement):
        frames = list(exercise.poses(skeleton))
        attachments = frames[0].attachments
        open_hands, open_spans = hand_shapes([f.open_hands for f in frames])
        for index in frames[0].swivels:
            swivels[index] = []
        loop = exercise.loop
        name, active = exercise.name, exercise.muscles
        count = len(frames)
        elevation, azimuth, side = exercise.elevation, exercise.azimuth, exercise.side
    else:
        attachments = exercise.animate(skeleton)
        loop = getattr(exercise, "LOOP", True)
        name, active, count = exercise.NAME, exercise.ACTIVE, exercise.FRAMES
        elevation, azimuth = ELEVATIONS.get(exercise), AZIMUTHS.get(exercise)
        side = getattr(exercise, "WORKING_SIDE", None)
    rotations = {b.name: [] for b in bones}
    root = []
    clouds = []
    skin = []
    lowest = []
    if frames:
        fixtures, bounds = encode_parts(frames, UP)
        clouds.extend(bounds)
    for frame in range(1, count + 1):
        if frames:
            pose = frames[frame - 1].pose
            transforms = {}
            for joint, delta in pose.delta.items():
                world = delta.to_4x4()
                world.translation = pose.head(joint) - delta @ pose.rest(joint)
                transforms[joint] = world
            root.append(quantize(UP @ (pose.root - pose.rest("pelvis")), 10000))
        else:
            bpy.context.scene.frame_set(frame)
            transforms = {b.name: b.matrix @ b.bone.matrix_local.inverted() for b in skeleton.pose.bones}
        for bone in skeleton.pose.bones:
            if frames:
                parent = pose.delta[bone.parent.name] if bone.parent else Matrix.Identity(3)
                matrix = UP @ parent.transposed() @ pose.delta[bone.name] @ UP.transposed()
            else:
                basis = UP @ bone.bone.matrix_local.to_3x3()
                matrix = basis @ bone.matrix_basis.to_3x3() @ basis.transposed()
                if not bone.parent:
                    root.append(quantize(basis @ bone.location, 10000))
            append_rotation(rotations[bone.name], matrix)
        posed = {name: gltf(matrix) for name, matrix in transforms.items()}
        clouds.append(surface.transformed(transforms) @ np.array(UP).T)
        skin.append(clouds[-1][:, 1].min())
        lowest.append(clouds[-1][clouds[-1][:, 1].argmin()])
        fists = {f"hand{s}" for s in (-1, 1) if not frames or s not in frames[frame - 1].open_hands}
        for joint, points in rigid.items():
            if joint.startswith("hand") and joint not in fists:
                points = opened[joint]
            clouds.append(apply(posed[joint], points))
        for index, (prop, joint, placement) in enumerate(attachments):
            if index in swivels:
                current = frames[frame - 1]
                item, mount, sample = current.attachments[index]
                assert index in current.swivels and (item, mount) == (prop, joint)
                assert (sample.translation - placement.translation).length < 0.0001
                placement = sample
                append_rotation(swivels[index], gltf(sample))
            world = gltf(placement)
            if joint:
                world = posed[joint] @ world
            clouds.append(apply(world, props[prop]["points"]))
    points = np.concatenate(clouds)
    low, high = points.min(axis=0), points.max(axis=0)
    center = (low + high) / 2
    radial = np.hypot(points[:, 0] - center[0], points[:, 2] - center[2])
    radius = radial.max()
    pitch = np.arctan2(0.61, 4)  # keep the default orbit safe for older viewers
    half = max(1.1, 1.03 * max(radius, (high[1] - low[1]) / 2 * np.cos(pitch) + radius * np.sin(pitch)))
    if elevation:
        # A point's maximum vertical displacement over a complete orbit.
        # Use its own radius so a wide bar does not shrink the whole figure.
        pitch = np.deg2rad(elevation)
        extent = abs(points[:, 1] - center[1]) * np.cos(pitch) + radial * np.sin(pitch)
        half = max(half, 1.03 * extent.max())
    print(name, "floor clearance", round(float(low[1]), 4),
          "skin", round(float(min(skin)), 4), "at sample", int(np.argmin(skin)),
          np.round(lowest[int(np.argmin(skin))], 3).tolist(),
          "view", [round(float(v), 3) for v in (*center, half)])
    placed = []
    for index, (prop, joint, placement) in enumerate(attachments):
        matrix = gltf(placement)
        offset = matrix.translation - (UP @ bones[joint].head_local if joint else ZERO)
        entry = dict(prop=prop)
        if joint:
            entry["joint"] = joint
        entry["offset"] = [round(v, 5) + 0 for v in offset]
        if matrix.to_quaternion().angle > 1e-6:
            entry["rotation"] = quaternion(matrix)
        if index in swivels:
            entry["swivel"] = swivels[index]
        placed.append(entry)
    motion = dict(version=4 if open_spans else 3 if fixtures or swivels else 2,
                  durationMs=(count - (0 if loop else 1)) * 50)
    if open_hands:
        motion["openHands"] = list(open_hands)
    if open_spans:
        motion["openSpans"] = open_spans
    if fixtures:
        motion["fixtures"] = fixtures
    if not loop:
        motion["loop"] = False
    if side:
        motion["workingSide"] = side
    if isinstance(exercise, Movement) and exercise.bilateral:
        motion["bilateral"] = exercise.bilateral
    if isinstance(exercise, Movement) and exercise.focus:
        motion["focus"] = exercise.focus
    if elevation:
        motion["elevation"] = elevation
    if azimuth:
        motion["azimuth"] = azimuth
    motion.update(view=[round(float(v), 3) for v in (*center, half)],
                  muscles=sorted(active), attachments=placed, root=root,
                  rotations={k: v for k, v in rotations.items() if any(q != (0, 0, 0, 32767) for q in v)})
    used = list(dict.fromkeys(prop for prop, _, _ in attachments))
    return zlib.compress(encode(motion), 9), used


def rest_points(objects):
    """Rest-pose vertices of the rigid hands and shoes, grouped by bone, in glTF metres."""
    graph = bpy.context.evaluated_depsgraph_get()
    groups = {}
    for obj in objects:
        evaluated = obj.evaluated_get(graph)
        data = evaluated.to_mesh()
        world = [UP @ (evaluated.matrix_world @ v.co) for v in data.vertices]
        groups.setdefault(obj.parent_bone, []).extend(world)
        evaluated.to_mesh_clear()
    return {name: np.array(points) for name, points in groups.items()}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--only", nargs="+", help="Update selected catalog keys in the existing manifest")
    parser.add_argument("--family", nargs="+", help="Update the variations in these motion modules")
    args = parser.parse_args()
    choices = {exercise.NAME: exercise for exercise in EXERCISES}
    variations = catalog()
    assert not choices.keys() & variations.keys()
    choices.update(variations)
    if args.family:
        selected = {key: move for key, move in variations.items()
                    if move.sample.__module__.split(".")[-1] in args.family}
    elif args.only:
        selected = {key: choices[key] for key in args.only}
    else:
        selected = choices
    assert selected, "No exercises selected"
    slugs = {key: re.sub("[^a-z0-9]+", "-", key).strip("-") for key in choices}
    assert len(set(slugs.values())) == len(slugs)
    start = time.perf_counter()
    bpy.ops.wm.read_factory_settings(use_empty=True)
    body = figure.mannequin(bpy.data.materials.new("Body"), triangles=figure.WEB_TRIANGLES)
    skeleton = rig.bind(body)
    surface = Skin(skeleton)
    bpy.context.view_layer.update()
    print("Shared body and rig setup seconds", round(time.perf_counter() - start, 4))
    props = {}
    equipment.equip(skeleton, web=True)
    bpy.context.view_layer.update()
    held = [o for o in bpy.context.scene.objects if o.parent == skeleton]
    bones = skeleton.data.bones
    for side in (-1, 1):
        equipment.grip(skeleton, side, body.active_material, web=True, opened=True)
    bpy.context.view_layer.update()
    spread = [o for o in bpy.context.scene.objects if o.parent == skeleton and o not in held]
    fingers = [o for o in held if o.parent_bone.startswith("hand")]
    changes = {-1: {}, 1: {}}
    body_vertices, body_indices = mesh([body, *held], bones, dict(zip(fingers, spread, strict=True)), changes)
    data = Glb().build("Athlete", body_vertices, body_indices, bones, changes)
    mannequin, mannequin_bytes = save("mannequin", "glb", data)
    rigid = rest_points(held)
    opened = rest_points(spread)
    for obj in [*held, *spread]:
        bpy.data.objects.remove(obj, do_unlink=True)
    for name, build in PROPS.items():
        parts = build()
        bpy.context.view_layer.update()
        vertices, indices = mesh(parts)
        file, size = save(name, "glb", Glb().build(name, vertices, indices))
        framed = [o for o in parts if not o.name.startswith("Cable")]
        points = local(mesh(framed)[0] if len(framed) < len(parts) else vertices)
        props[name] = dict(file=file, bytes=size, points=points)
        for obj in parts:
            bpy.data.objects.remove(obj, do_unlink=True)
    for name, build in conditioning_props.PROPS.items():
        glb = Glb()
        points = conditioning_props.assemble(glb, build)
        file, size = save(name, "glb", glb.finish())
        props[name] = dict(file=file, bytes=size, points=points)
    manifest = ROOT / "src/data/howtos/rig.json"
    demos = {}
    if args.only or args.family:
        previous = json.loads(manifest.read_text(encoding="utf-8"))
        if previous["mannequin"] != mannequin:
            # A rig with the same rest mesh plus optional hand shapes preserves
            # every existing closed-grip track, including its camera bounds.
            rest = Glb().build("Athlete", body_vertices, body_indices, bones)
            assert (MEDIA / previous["mannequin"]).read_bytes() == rest, "Rig changed, run the full export"
        demos.update(previous["demos"])
    for name, exercise in selected.items():
        tick = time.perf_counter()
        print("Sampling", name, flush=True)
        data, used = track(skeleton, surface, exercise, props, rigid, opened)
        motion, track_bytes = save(slugs[name], "track", data)
        print(name, "track seconds", round(time.perf_counter() - tick, 4))
        variant = exercise.variant if isinstance(exercise, Movement) else getattr(exercise, "VARIANT", None)
        demo = dict(variant=variant) if variant else {}
        demos[name] = dict(demo, props=used, track=motion, trackBytes=track_bytes)
        preview = exercise.preview if isinstance(exercise, Movement) else getattr(exercise, "PREVIEW", None)
        if preview is not None:
            demos[name]["preview"] = preview
        skeleton.animation_data_clear()
        for bone in skeleton.pose.bones:
            bone.matrix_basis = Matrix.Identity(4)
        bpy.context.view_layer.update()
    used = {prop for demo in demos.values() for prop in demo["props"]}
    assets = dict(mannequin=mannequin, mannequinBytes=mannequin_bytes,
                  props={k: dict(file=v["file"], bytes=v["bytes"]) for k, v in props.items() if k in used},
                  demos=demos)
    # The app may be running while a batch is being authored. Readers see
    # either complete manifest even if a watcher briefly holds the old file.
    pending = manifest.with_suffix(".json.part")
    pending.write_text(json.dumps(assets, indent=2) + "\n", encoding="utf-8", newline="\n")
    pending.replace(manifest)
    print("Total seconds including geometry", round(time.perf_counter() - start, 3))


if __name__ == "__main__":
    main()
