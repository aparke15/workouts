"""Profiles in metres, facing -Y. Fuse the forms before binding or unwrapping."""

import itertools
import json
import math
from pathlib import Path

import bmesh
import bpy
import numpy as np

CHARTS = json.loads((Path(__file__).resolve().parents[2] / "src/data/howtos/charts.json").read_text())
WEB_TRIANGLES = 5850  # before refining bends and adding the hands and shoes
HIP_SEAM = 1.015

# height, lateral centre, depth centre, half width, half depth
TORSO = [
    (0.833, 0, 0, 0.065, 0.064),
    (0.88, 0, 0.008, 0.148, 0.102),
    (0.97, 0, 0.01, 0.169, 0.123),
    (1.07, 0, 0, 0.15, 0.105),
    (1.15, 0, 0, 0.14, 0.101),
    (1.25, 0, 0, 0.158, 0.113),
    (1.345, 0, 0, 0.18, 0.124),
    (1.38, 0, -0.002, 0.194, 0.132),
    (1.415, 0, -0.003, 0.206, 0.134),
    (1.452, 0, -0.002, 0.21, 0.125),
    (1.49, 0, 0, 0.21, 0.106),
    (1.515, 0, 0.002, 0.206, 0.093),
    (1.535, 0, 0.004, 0.193, 0.081),
    (1.552, 0, 0.007, 0.165, 0.076),
    (1.571, 0, 0.01, 0.12, 0.073),
    (1.596, 0, 0.011, 0.082, 0.07),
    (1.62, 0, 0.008, 0.068, 0.066),
    (1.66, 0, 0, 0.062, 0.062),
]
HEAD = [
    (1.602, 0, -0.065, 0.032, 0.045),
    (1.64, 0, -0.036, 0.071, 0.088),
    (1.679, 0, -0.022, 0.083, 0.103),
    (1.715, 0, -0.014, 0.089, 0.109),
    (1.748, 0, -0.01, 0.09, 0.109),
    (1.779, 0, -0.008, 0.085, 0.1),
    (1.807, 0, -0.006, 0.073, 0.085),
    (1.833, 0, 0, 0.047, 0.055),
    (1.842, 0, 0, 0.019, 0.022),
]
ARM = [
    # Continue through the wrist into the palm. Leave a channel at the
    # grip centre (0.306, -0.013, 0.805) for a bar under the curled fingers.
    (0.777, 0.306, 0.007, 0.041, 0.010),
    (0.792, 0.306, 0.020, 0.051, 0.015),
    (0.810, 0.306, 0.020, 0.051, 0.019),
    (0.825, 0.306, 0.012, 0.050, 0.021),
    (0.842, 0.306, -0.001, 0.049, 0.026),
    (0.858, 0.304, -0.006, 0.043, 0.029),
    (0.885, 0.300, -0.010, 0.034, 0.032),
    (0.932, 0.296, -0.007, 0.036, 0.04),
    (1.055, 0.286, 0, 0.056, 0.063),
    (1.106, 0.282, 0, 0.056, 0.062),
    (1.17, 0.278, 0, 0.047, 0.052),
    (1.23, 0.273, 0, 0.055, 0.066),
    (1.31, 0.265, 0, 0.063, 0.078),
    (1.363, 0.261, 0, 0.057, 0.069),
    (1.4, 0.247, 0, 0.068, 0.077),
    (1.445, 0.237, 0, 0.078, 0.088),
    (1.482, 0.23, 0, 0.079, 0.085),
    (1.509, 0.222, 0, 0.074, 0.075),
    (1.529, 0.211, 0, 0.062, 0.06),
    (1.544, 0.195, 0, 0.044, 0.043),
    (1.552, 0.17, 0, 0.029, 0.029),
]
LEG = [
    (0.046, 0.128, 0, 0.034, 0.043),
    (0.127, 0.128, 0, 0.034, 0.042),
    (0.215, 0.125, 0, 0.042, 0.048),
    (0.343, 0.116, 0.005, 0.067, 0.081),
    (0.399, 0.113, 0.006, 0.066, 0.078),
    (0.49, 0.108, -0.021, 0.054, 0.061),
    (0.536, 0.106, -0.026, 0.059, 0.068),
    (0.589, 0.104, -0.019, 0.065, 0.074),
    (0.706, 0.10, -0.008, 0.087, 0.105),
    (0.794, 0.1, 0, 0.088, 0.114),
    (0.844, 0.097, 0.003, 0.091, 0.119),
    (0.914, 0.085, 0.012, 0.095, 0.121),
    (0.979, 0.078, 0, 0.084, 0.102),
]
GLUTE = [
    (0.783, 0.09, 0.034, 0.052, 0.065),
    (0.835, 0.091, 0.047, 0.076, 0.079),
    (0.894, 0.081, 0.052, 0.09, 0.089),
    (0.944, 0.077, 0.048, 0.089, 0.09),
    (1.005, 0.068, 0.041, 0.078, 0.081),
    (1.065, 0.055, 0.029, 0.064, 0.068),
]


def loft(vertices, faces, profile, side=1, count=40):
    start = len(vertices)
    for row, (height, center, depth, width, radius) in enumerate(profile):
        ring = len(vertices)
        for step in range(count):
            angle = math.tau * step / count
            vertices.append(
                (
                    side * center + width * math.cos(angle),
                    depth + radius * math.sin(angle),
                    height,
                )
            )
            if row:
                current = ring + step
                following = ring + (step + 1) % count
                faces.append((current - count, following - count, following, current))
    faces.extend(
        [tuple(reversed(range(start, start + count))), tuple(range(ring, ring + count))]
    )


def surface(name, vertices, faces, material):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(vertices, [], faces)
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    mesh.materials.append(material)
    for face in mesh.polygons:
        face.use_smooth = True
    return obj


def chart_for(point):
    lateral = abs(point.x)
    if point.z < HIP_SEAM and lateral < 0.205:
        return "leg"
    if lateral > 0.195 and point.z < 1.59:
        return "arm"
    return "trunk"


def smoothstep(t):
    t = min(1, max(0, t))
    return t * t * (3 - 2 * t)


def longitude(chart, point, side):
    profile = {"leg": LEG, "arm": ARM, "trunk": TORSO}[chart]
    height = max(profile[0][0], min(point.z, profile[-1][0]))
    for low, high in itertools.pairwise(profile):
        if height <= high[0]:
            t = (height - low[0]) / (high[0] - low[0])
            _, center, depth, width, radius = (a + t * (b - a) for a, b in zip(low, high))
            break
    x = point.x if chart == "trunk" else point.x * side
    front = (depth - point.y) / radius
    if chart == "arm":
        # The deltoid wraps the humeral head. The final loft rings turn
        # medially into the neck and are no longer the centre of the arm.
        center = max(center, 0.231)
    if chart == "leg" and x < center:
        # At the fused hips the inner thigh disappears. Bring the medial
        # meridian up to the midline so the two glutes stay separate.
        front *= 1 - smoothstep((point.z - 0.775) / 0.095) * (1 - max(0, x) / center)
    angle = math.atan2((x - center) / width, front)
    if chart == "trunk":
        # The ribcage stops curving round at the armpit. Project across
        # the chest and scapulae there, returning to a full wrap at the neck.
        # The shrinking neck rings are a poor frame for the lateral
        # shoulder shelf. Use one ellipse across the top of the shoulders
        # and fade the planar projection out before crossing the ridge.
        shelf = smoothstep((abs(x) - 0.09) / 0.041) * smoothstep((height - 1.475) / 0.056)
        angle += shelf * (math.atan2(x * 0.47, 0.006 - point.y) - angle)
        flat = (smoothstep((height - 1.315) / 0.07) * smoothstep((1.564 - height) / 0.068)
                * smoothstep((abs(point.y - depth) - 0.015) / 0.055))
        across = abs(x) * math.radians(60) / 0.195
        if front < 0:
            across = math.pi - across
        angle += flat * (math.copysign(across, angle) - angle)
    return angle


def unwrap(mesh):
    uv = mesh.uv_layers.new()
    for face in mesh.polygons:
        chart = chart_for(face.center)
        layout = CHARTS[chart]
        top, bottom = layout["top"], layout["bottom"]
        side = 1 if face.center.x > 0 else -1
        # A whole cap sampling a single neutral texel cannot pull in distant
        # ink through a steep UV derivative and the texture's mip pyramid.
        heights = [mesh.vertices[i].co.z for i in face.vertices]
        if (min(heights) > 1.645 or max(heights) < 0.12 or
                chart == "arm" and (max(heights) < 0.892 or min(heights) > 1.537)):
            for loop in face.loop_indices:
                uv.data[loop].uv = (0.5, 1)
            continue
        for loop in face.loop_indices:
            point = mesh.vertices[mesh.loops[loop].vertex_index].co
            angle = longitude(chart, point, side)
            height = point.z
            if chart == "trunk":
                # The shoulder shelf is almost horizontal. Carry the vertical
                # coordinate up its slope to give the collar room to turn.
                wrap = smoothstep((height - 1.49) / 0.065)
                height += wrap * (0.165 - max(0.085, abs(point.x))) * 0.36
            fraction = max(0.02, min(0.98, (top - 1000 * height) / (top - bottom)))
            uv.data[loop].uv = (
                0.5 + angle / math.tau,
                1 - (layout["row"] + fraction) / len(CHARTS),
            )
        # Never interpolate through the entire map across the rear seam.
        coords = [uv.data[i].uv for i in face.loop_indices]
        if max(p.x for p in coords) - min(p.x for p in coords) > 0.5:
            for coord in coords:
                if coord.x < 0.5:
                    coord.x += 1


def relief(mesh):
    """Shape the continuous skin in the rest pose, before decimation and binding."""
    xyz = np.empty(len(mesh.vertices) * 3, dtype=np.float32)
    mesh.vertices.foreach_get("co", xyz)
    x, y, z = xyz.reshape(-1, 3).T
    lateral = np.abs(x)

    def belly(mid, height, width, length):
        return np.exp(-(((lateral - mid) / width) ** 2 + ((z - height) / length) ** 2))

    # Leave the sternum and linea alba between paired, gently rounded forms.
    front = np.clip(-y / 0.085, 0, 1)
    back = np.clip(y / 0.09, 0, 1)
    chest = 0.014 * belly(0.093, 1.412, 0.074, 0.063) - 0.005 * belly(0, 1.42, 0.016, 0.092)
    abdomen = sum(belly(0.036, h, 0.032, 0.035) for h in (1.305, 1.244, 1.184))
    y -= front * (chest + 0.004 * abdomen + 0.006 * belly(0.265, 1.302, 0.044, 0.07))
    # A shallow spinal furrow and a separate volume on either side of the pelvis.
    y += back * (0.005 * belly(0.09, 1.405, 0.063, 0.1) - 0.005 * belly(0, 1.36, 0.019, 0.19)
                 - 0.016 * belly(0, 0.887, 0.022, 0.086))
    y -= front * (0.006 * belly(0.115, 0.718, 0.056, 0.097) + 0.005 * belly(0.076, 0.6, 0.033, 0.049))
    y += back * (0.008 * belly(0.09, 0.355, 0.029, 0.077) + 0.005 * belly(0.14, 0.38, 0.027, 0.07))
    mesh.vertices.foreach_set("co", xyz)
    mesh.update()


def mannequin(material, triangles=None):
    vertices, faces = [], []
    for profile in (TORSO, HEAD):
        loft(vertices, faces, profile)
    for side in (-1, 1):
        for profile in (ARM, LEG, GLUTE):
            loft(vertices, faces, profile, side)
    body = surface("Athlete", vertices, faces, material)
    bpy.context.view_layer.objects.active = body
    body.data.remesh_voxel_size = 0.009
    bpy.ops.object.voxel_remesh()
    smooth = body.modifiers.new("Blend junctions", "SMOOTH")
    smooth.factor = 0.85
    smooth.iterations = 6
    bpy.ops.object.modifier_apply(modifier=smooth.name)
    relief(body.data)
    if triangles:
        # Collapse before UV seams or bone weights exist, then check the result.
        decimate = body.modifiers.new("Web mesh", "DECIMATE")
        decimate.ratio = triangles / len(body.data.loop_triangles)
        decimate.use_collapse_triangulate = True
        bpy.ops.object.modifier_apply(modifier=decimate.name)
    # Voxel meshing and edge collapse are not symmetric. Weld a real
    # centre seam so no triangle straddles the two mirrored hip charts.
    mirror = body.modifiers.new("Paired anatomy", "MIRROR")
    mirror.use_bisect_axis[0] = True
    mirror.merge_threshold = 0.0005
    bpy.ops.object.modifier_apply(modifier=mirror.name)
    mesh = body.data
    check = bmesh.new()
    check.from_mesh(mesh)
    if triangles:
        # A centre-of-face cutoff alone lets a long triangle take bites
        # out of either chart. Give the waist a shared ring of vertices.
        waist = [f for f in check.faces if abs(f.calc_center_median().x) < 0.21]
        bmesh.ops.bisect_plane(check, geom=waist + list(dict.fromkeys(e for f in waist for e in f.edges)),
                               dist=1e-5, plane_co=(0, 0, HIP_SEAM), plane_no=(0, 0, 1))
        # Decimation sees a nearly straight surface in the rest pose.
        # Sample long edges again where the joint weights change quickly.
        edges = []
        for edge in check.edges:
            a, b = (v.co for v in edge.verts)
            mid = (a + b) / 2
            x, z = abs(mid.x), mid.z
            dx, dz = abs(a.x - b.x), abs(a.z - b.z)
            # The underarm changes curvature most sharply at full reach.
            shoulder = 0.025 if 0.165 < x < 0.25 and 1.30 < z < 1.44 else 0.031
            if (x > 0.20 and abs(z - 1.17) < 0.067 and dz > 0.018 or
                    0.705 < z < HIP_SEAM and x < 0.20 and max(dz, dx if x < 0.07 else 0) > 0.045 or
                    0.435 < z < 0.585 and dz > 0.049 or
                    x > 0.145 and 1.24 < z < 1.54 and math.hypot(dx, dz * 0.54) > shoulder or
                    1.52 < z < 1.6 and x < 0.165 and dz > 0.021):
                edges.append(edge)
        bmesh.ops.subdivide_edges(check, edges=edges, cuts=1)
        bmesh.ops.triangulate(check, faces=[face for face in check.faces if len(face.verts) > 3])
        # Rotate thin diagonals across the shoulder so a bend doesn't
        # fold the small triangles left over from subdividing curved edges.
        caps = [f for f in check.faces if 0.14 < abs(f.calc_center_median().x) < 0.31
                and 1.26 < f.calc_center_median().z < 1.55]
        bmesh.ops.beautify_fill(check, faces=caps, edges=list(dict.fromkeys(e for f in caps for e in f.edges)),
                                method="ANGLE")
        check.to_mesh(mesh)
    assert all(edge.is_manifold for edge in check.edges)
    check.verts.ensure_lookup_table()
    pending = [check.verts[0]]
    connected = set()
    while pending:
        vertex = pending.pop()
        if vertex not in connected:
            connected.add(vertex)
            pending.extend(edge.other_vert(vertex) for edge in vertex.link_edges)
    assert len(connected) == len(check.verts)
    check.free()
    for face in mesh.polygons:
        face.use_smooth = True
    unwrap(mesh)
    return body
