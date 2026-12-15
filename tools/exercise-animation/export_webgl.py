"""Generate self-contained KHR_mesh_quantization GLBs and zlib JSON motion tracks."""

import hashlib
import json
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
import cables_props
import conditioning_props
import rig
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
PROPS = (equipment.PROPS | hips_props.PROPS | leg_machines_props.PROPS
         | presses_props.PROPS | {"pull-up-bar": pulls_props.pull_up_bar} | cables_props.PROPS)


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

    def build(self, name, vertices, indices, bones=None):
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


def mesh(objects, bones=None, origin=ZERO):
    vertices, indices = {}, []
    graph = bpy.context.evaluated_depsgraph_get()
    for obj in objects:
        body = obj.name == "Athlete"
        evaluated = obj.evaluated_get(graph)
        data = obj.data if body else evaluated.to_mesh()
        transform = evaluated.matrix_world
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
                pos = quantize(UP @ (transform @ v.co - origin), 32767 / 2)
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
                corners.append(key)
            # Blender may vary the face order on generated primitives. Preserve winding.
            a, b, c = corners
            faces.append(min((a, b, c), (b, c, a), (c, a, b)))
        if not body:
            faces.sort()
        indices.extend(vertices.setdefault(k, len(vertices)) for face in faces for k in face)
        if not body:
            evaluated.to_mesh_clear()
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


def track(skeleton, body, exercise, props, rigid):
    """Sample the keyed motion, place the props and frame the whole movement."""
    bones = skeleton.data.bones
    attachments = exercise.animate(skeleton)
    loop = getattr(exercise, "LOOP", True)
    rotations = {b.name: [] for b in bones}
    root = []
    clouds = []
    skin = []
    lowest = []
    for frame in range(1, exercise.FRAMES + 1):
        bpy.context.scene.frame_set(frame)
        for bone in skeleton.pose.bones:
            basis = UP @ bone.bone.matrix_local.to_3x3()
            matrix = basis @ bone.matrix_basis.to_3x3() @ basis.transposed()
            q = matrix.to_quaternion()
            q = quantize((q.x, q.y, q.z, q.w), 32767)
            samples = rotations[bone.name]
            # Keep neighbouring samples in one hemisphere for linear readers.
            if samples and sum(a * b for a, b in zip(samples[-1], q)) < 0:
                q = tuple(-v for v in q)
            samples.append(q)
            if not bone.parent:
                root.append(quantize(basis @ bone.location, 10000))
        graph = bpy.context.evaluated_depsgraph_get()
        evaluated = body.evaluated_get(graph)
        data = evaluated.to_mesh()
        coords = np.empty(len(data.vertices) * 3)
        data.vertices.foreach_get("co", coords)
        evaluated.to_mesh_clear()
        posed = {b.name: gltf(b.matrix @ b.bone.matrix_local.inverted()) for b in skeleton.pose.bones}
        clouds.append(coords.reshape(-1, 3) @ np.array(UP).T)
        skin.append(clouds[-1][:, 1].min())
        lowest.append(clouds[-1][clouds[-1][:, 1].argmin()])
        for name, points in rigid.items():
            clouds.append(apply(posed[name], points))
        for prop, joint, placement in attachments:
            world = gltf(placement)
            if joint:
                world = posed[joint] @ world
            clouds.append(apply(world, props[prop]["points"]))
    points = np.concatenate(clouds)
    low, high = points.min(axis=0), points.max(axis=0)
    center = (low + high) / 2
    radius = np.hypot(points[:, 0] - center[0], points[:, 2] - center[2]).max()
    pitch = np.arctan2(0.61, 4)  # the viewer's fixed camera elevation
    half = max(1.1, 1.03 * max(radius, (high[1] - low[1]) / 2 * np.cos(pitch) + radius * np.sin(pitch)))
    print(exercise.NAME, "floor clearance", round(float(low[1]), 4),
          "skin", round(float(min(skin)), 4), "at sample", int(np.argmin(skin)),
          np.round(lowest[int(np.argmin(skin))], 3).tolist(),
          "view", [round(float(v), 3) for v in (*center, half)])
    placed = []
    for prop, joint, placement in attachments:
        matrix = gltf(placement)
        offset = matrix.translation - (UP @ bones[joint].head_local if joint else ZERO)
        entry = dict(prop=prop)
        if joint:
            entry["joint"] = joint
        entry["offset"] = [round(v, 5) + 0 for v in offset]
        if matrix.to_quaternion().angle > 1e-6:
            entry["rotation"] = quaternion(matrix)
        placed.append(entry)
    motion = dict(version=2, durationMs=(exercise.FRAMES - (0 if loop else 1)) * 50)
    if not loop:
        motion["loop"] = False
    motion.update(view=[round(float(v), 3) for v in (*center, half)],
                  muscles=sorted(exercise.ACTIVE), attachments=placed, root=root,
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
    start = time.perf_counter()
    bpy.ops.wm.read_factory_settings(use_empty=True)
    body = figure.mannequin(bpy.data.materials.new("Body"), triangles=7600)
    skeleton = rig.bind(body)
    bpy.context.view_layer.update()
    print("Shared body and rig setup seconds", round(time.perf_counter() - start, 4))
    props = {}
    rigid = None
    # The hands and shoes come from the first grip pass, the original props from both.
    for name, barbell in (("dumbbell", False), ("barbell", True)):
        equipment.equip(skeleton, barbell=barbell, web=True)
        bpy.context.view_layer.update()
        objects = [o for o in bpy.context.scene.objects if o.parent == skeleton]
        held = [o for o in objects if o.parent_bone.startswith("foot")
                or o.active_material.name.startswith("Hands")]
        if rigid is None:
            # Look the bones up after equipping. Blender may reallocate them.
            bones = skeleton.data.bones
            data = Glb().build("Athlete", *mesh([body, *held], bones), bones)
            mannequin, mannequin_bytes = save("mannequin", "glb", data)
            rigid = rest_points(held)
        parts = [o for o in objects if o not in held and o.parent_bone == "hand1"]
        center = equipment.handle(skeleton, 1)
        if barbell:
            center.x = 0
        vertices, indices = mesh(parts, origin=center)
        file, size = save(name, "glb", Glb().build(name, vertices, indices))
        props[name] = dict(file=file, bytes=size, points=local(vertices))
        for obj in objects:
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
    demos = {}
    for exercise in EXERCISES:
        tick = time.perf_counter()
        name = exercise.NAME
        data, used = track(skeleton, body, exercise, props, rigid)
        motion, track_bytes = save(name.replace(" ", "-"), "track", data)
        print(name, "track seconds", round(time.perf_counter() - tick, 4))
        demo = dict(variant=exercise.VARIANT) if getattr(exercise, "VARIANT", None) else {}
        demos[name] = dict(demo, props=used, track=motion, trackBytes=track_bytes)
        skeleton.animation_data_clear()
        for bone in skeleton.pose.bones:
            bone.matrix_basis = Matrix.Identity(4)
        bpy.context.view_layer.update()
    used = {prop for demo in demos.values() for prop in demo["props"]}
    manifest = ROOT / "src/data/howtos/rig.json"
    assets = dict(mannequin=mannequin, mannequinBytes=mannequin_bytes,
                  props={k: dict(file=v["file"], bytes=v["bytes"]) for k, v in props.items() if k in used},
                  demos=demos)
    manifest.write_text(json.dumps(assets, indent=2) + "\n", encoding="utf-8", newline="\n")
    print("Total seconds including geometry", round(time.perf_counter() - start, 3))


if __name__ == "__main__":
    main()
