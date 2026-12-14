"""Profiles in metres, facing -Y. Fuse the forms before binding or unwrapping."""

import itertools
import math

import bmesh
import bpy

from atlas import CHARTS

# height, lateral centre, depth centre, half width, half depth
TORSO = [
    (0.833, 0, 0, 0.065, 0.064),
    (0.88, 0, 0.008, 0.148, 0.102),
    (0.97, 0, 0.01, 0.169, 0.123),
    (1.07, 0, 0, 0.15, 0.105),
    (1.15, 0, 0, 0.14, 0.101),
    (1.25, 0, 0, 0.158, 0.113),
    (1.36, 0, 0, 0.195, 0.13),
    (1.415, 0, -0.004, 0.206, 0.135),
    (1.49, 0, 0, 0.21, 0.106),
    (1.54, 0, 0, 0.203, 0.083),
    (1.59, 0, 0, 0.069, 0.069),
    (1.66, 0, 0, 0.062, 0.062),
]
HEAD = [
    (1.602, 0, -0.065, 0.032, 0.045),
    (1.64, 0, -0.036, 0.071, 0.088),
    (1.707, 0, -0.014, 0.088, 0.109),
    (1.763, 0, -0.009, 0.09, 0.105),
    (1.807, 0, -0.006, 0.073, 0.085),
    (1.833, 0, 0, 0.047, 0.055),
    (1.842, 0, 0, 0.019, 0.022),
]
ARM = [
    (0.86, 0.30, -0.01, 0.032, 0.033),
    (0.932, 0.296, -0.007, 0.036, 0.04),
    (1.055, 0.286, 0, 0.056, 0.063),
    (1.106, 0.282, 0, 0.056, 0.062),
    (1.17, 0.278, 0, 0.047, 0.052),
    (1.23, 0.273, 0, 0.055, 0.066),
    (1.31, 0.265, 0, 0.063, 0.078),
    (1.38, 0.249, 0, 0.061, 0.069),
    (1.445, 0.237, 0, 0.077, 0.087),
    (1.486, 0.23, 0, 0.074, 0.082),
    (1.518, 0.215, 0, 0.065, 0.068),
    (1.545, 0.18, 0, 0.048, 0.049),
    (1.562, 0.145, 0, 0.023, 0.031),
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
    (0.815, 0.094, 0, 0.093, 0.115),
    (0.914, 0.085, 0.012, 0.095, 0.121),
    (0.979, 0.078, 0, 0.084, 0.102),
]
GLUTE = [
    (0.783, 0.09, 0.034, 0.052, 0.065),
    (0.835, 0.085, 0.047, 0.078, 0.079),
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
    if point.z < 1.015 and lateral < 0.211:
        return "leg"
    if lateral > 0.207 and point.z < 1.59:
        return "arm"
    return "trunk"


def unwrap(mesh):
    uv = mesh.uv_layers.new()
    for face in mesh.polygons:
        chart = chart_for(face.center)
        index = list(CHARTS).index(chart)
        _, _, top, bottom = CHARTS[chart]
        side = 1 if face.center.x > 0 else -1
        profile = {"leg": LEG, "arm": ARM, "trunk": TORSO}[chart]
        for loop in face.loop_indices:
            point = mesh.vertices[mesh.loops[loop].vertex_index].co
            lateral = point.x if chart == "trunk" else point.x * side
            height = max(profile[0][0], min(point.z, profile[-1][0]))
            for low, high in itertools.pairwise(profile):
                if height <= high[0]:
                    factor = (height - low[0]) / (high[0] - low[0])
                    _, center, depth, width, radius = [
                        a + factor * (b - a) for a, b in zip(low, high)
                    ]
                    break
            angle = math.atan2((lateral - center) / width, (depth - point.y) / radius)
            fraction = max(0.002, min(0.998, (top - point.z) / (top - bottom)))
            uv.data[loop].uv = (
                0.5 + angle / math.tau,
                1 - (index + fraction) / len(CHARTS),
            )
        # Never interpolate through the entire map across the rear seam.
        coords = [uv.data[i].uv for i in face.loop_indices]
        if max(p.x for p in coords) - min(p.x for p in coords) > 0.5:
            for coord in coords:
                if coord.x < 0.5:
                    coord.x += 1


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
    if triangles:
        # Collapse before UV seams or bone weights exist, then check the result.
        decimate = body.modifiers.new("Web mesh", "DECIMATE")
        decimate.ratio = triangles / len(body.data.loop_triangles)
        decimate.use_collapse_triangulate = True
        bpy.ops.object.modifier_apply(modifier=decimate.name)
    mesh = body.data
    check = bmesh.new()
    check.from_mesh(mesh)
    if triangles:
        # Long edges surviving collapse skip over the bend. Sample the
        # elbow falloff again at their midpoints before binding and UVs.
        edges = []
        for edge in check.edges:
            a, b = (v.co for v in edge.verts)
            mid = (a + b) / 2
            if abs(mid.x) > 0.2 and abs(mid.z - 1.17) < 0.067 and abs(a.z - b.z) > 0.012:
                edges.append(edge)
        bmesh.ops.subdivide_edges(check, edges=edges, cuts=1)
        bmesh.ops.triangulate(check, faces=[face for face in check.faces if len(face.verts) > 3])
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
