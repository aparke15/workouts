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
import rig
from exercises import bicep_curl, romanian_deadlift

ROOT = Path(__file__).resolve().parents[2]
MEDIA = ROOT / "public/exercise-media"
UP = Matrix.Rotation(-np.pi / 2, 3, "X")  # glTF Y up, front +Z
ZERO = Vector((0, 0, 0))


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
        if kind != "MAT4":
            view["target"] = 34963 if kind == "SCALAR" else 34962
        # glTF vertex elements start on four-byte boundaries.
        if kind == "VEC3":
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
        for tri in data.loop_triangles:
            corners = []
            for i in tri.loops:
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


def track(skeleton, exercise, barbell):
    bones = skeleton.data.bones
    exercise.animate(skeleton)
    rotations = {b.name: [] for b in bones}
    root = []
    for frame in range(1, exercise.FRAMES + 1):
        bpy.context.scene.frame_set(frame)
        for bone in skeleton.pose.bones:
            basis = UP @ bone.bone.matrix_local.to_3x3()
            matrix = basis @ bone.matrix_basis.to_3x3() @ basis.transposed()
            q = matrix.to_quaternion()
            rotations[bone.name].append(quantize((q.x, q.y, q.z, q.w), 32767))
            if not bone.parent:
                root.append(quantize(basis @ bone.location, 10000))
    attachments = []
    for side in ([1] if barbell else [-1, 1]):
        name = f"hand{side}"
        offset = equipment.handle(skeleton, side) - bones[name].head_local
        if barbell:
            offset.x -= equipment.handle(skeleton, side).x
        attachments.append(dict(joint=name, offset=list(UP @ offset)))
    motion = dict(version=1, durationMs=exercise.FRAMES * 50, muscles=sorted(exercise.ACTIVE),
                  attachments=attachments, root=root,
                  rotations={k: v for k, v in rotations.items() if any(q != (0, 0, 0, 32767) for q in v)})
    return zlib.compress(encode(motion), 9)


def main():
    start = time.perf_counter()
    bpy.ops.wm.read_factory_settings(use_empty=True)
    body = figure.mannequin(bpy.data.materials.new("Body"), triangles=7600)
    skeleton = rig.bind(body)
    bpy.context.view_layer.update()
    print("Shared body and rig setup seconds", round(time.perf_counter() - start, 4))
    demos = {}
    for exercise, barbell in [(bicep_curl, False), (romanian_deadlift, True)]:
        exercise_start = time.perf_counter()
        name = exercise.__name__.split(".")[-1].replace("_", "-")
        equipment.equip(skeleton, barbell=barbell, web=True)
        bpy.context.view_layer.update()
        objects = [o for o in bpy.context.scene.objects if o.parent == skeleton]
        rigid = [o for o in objects if o.parent_bone.startswith("foot")
                 or o.active_material.name.startswith("Hands")]
        if not barbell:
            bones = skeleton.data.bones
            data = Glb().build("Athlete", *mesh([body, *rigid], bones), bones)
            mannequin, mannequin_bytes = save("mannequin", "glb", data)
        prop = "barbell" if barbell else "dumbbell"
        parts = [o for o in objects if o not in rigid and o.parent_bone == "hand1"]
        center = equipment.handle(skeleton, 1)
        if barbell:
            center.x = 0
        data = Glb().build(prop, *mesh(parts, origin=center))
        props, prop_bytes = save(prop, "glb", data)
        for obj in objects:
            bpy.data.objects.remove(obj, do_unlink=True)
        tick = time.perf_counter()
        motion, track_bytes = save(name, "track", track(skeleton, exercise, barbell))
        finish = time.perf_counter()
        print(name, "track seconds", round(finish - tick, 4),
              "including geometry", round(finish - exercise_start, 4))
        demos[name.replace("-", " ")] = dict(
            prop=props, propBytes=prop_bytes, track=motion, trackBytes=track_bytes
        )
        skeleton.animation_data_clear()
        for bone in skeleton.pose.bones:
            bone.matrix_basis = Matrix.Identity(4)
        bpy.context.view_layer.update()
    manifest = ROOT / "src/data/howtos/rig.json"
    assets = dict(mannequin=mannequin, mannequinBytes=mannequin_bytes, demos=demos)
    manifest.write_text(json.dumps(assets, indent=2) + "\n", encoding="utf-8", newline="\n")
    print("Total seconds including geometry", round(time.perf_counter() - start, 3))


if __name__ == "__main__":
    main()
