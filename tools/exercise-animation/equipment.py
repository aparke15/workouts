import math

import bpy
from mathutils import Matrix, Vector

from figure import loft, surface
from materials import matte


def attach(obj, rig, bone, transform):
    obj.parent = rig
    obj.parent_type = "BONE"
    obj.parent_bone = bone
    obj.matrix_world = transform


def handle(rig, side):
    return rig.data.bones[f"hand{side}"].head_local + Vector((side * 0.006, -0.003, -0.085))


def free_weight(kind, web=False):
    """Build at the grip origin. Both renderers use the track's placement."""
    rubber, steel = _materials()
    parts = []

    def disc(label, x, radius, length, material, segments=48):
        bpy.ops.mesh.primitive_cylinder_add(
            vertices=min(segments, 32) if web else segments, radius=radius, depth=length
        )
        obj = bpy.context.object
        obj.name = label
        obj.data.materials.append(material)
        bevel = obj.modifiers.new("Chamfer", "BEVEL")
        bevel.width = min(0.008, length * 0.24)
        bevel.segments = 1 if web else 3
        obj.modifiers.new("Face normals", "WEIGHTED_NORMAL")
        obj.matrix_world = Matrix.Translation((x, 0, 0)) @ Matrix.Rotation(math.pi / 2, 4, "Y")
        parts.append(obj)

    if kind == "barbell":
        disc("Bar", 0, 0.015, 1.98, steel)
        for end in (-1, 1):
            disc("Sleeve", end * 0.82, 0.025, 0.36, steel)
            disc("Stop", end * 0.645, 0.043, 0.032, steel)
            disc("Plate", end * 0.704, 0.205, 0.08, rubber, 96)
            disc("Hub", end * 0.746, 0.063, 0.01, steel)
    elif kind == "dumbbell":
        if web:
            disc("Shaft", 0, 0.016, 0.16, steel, 12)
        else:
            # Stagger alternate rings for the cross-cut texture on the shaft.
            vertices, faces = [], []
            for row in range(81):
                for column in range(40):
                    angle = math.tau * column / 40
                    radius = 0.016 if (column + row) % 2 else 0.01545
                    vertices.append(
                        (
                            (row - 40) * 0.002,
                            radius * math.cos(angle),
                            radius * math.sin(angle),
                        )
                    )
                    if row:
                        current = row * 40 + column
                        following = row * 40 + (column + 1) % 40
                        faces.append((current - 40, following - 40, following, current))
            shaft = surface("Knurled steel", vertices, faces, steel)
            for face in shaft.data.polygons:
                face.use_smooth = False
            parts.append(shaft)
        for end in (-1, 1):
            disc("Collar", end * 0.079, 0.028, 0.022, steel)
            disc("Rubber", end * 0.111, 0.074, 0.054, rubber, 8)
            disc("Hub", end * 0.139, 0.032, 0.006, steel)
            disc("Inset", end * 0.143, 0.024, 0.005, rubber)
    else:
        raise ValueError(kind)
    return parts


def grip(rig, side, skin, web=False, opened=False):
    bone = f"hand{side}"
    center = handle(rig, side)

    def place(obj, offset, rotation=None):
        if rotation is None:
            rotation = Matrix.Identity(4)
        attach(obj, rig, bone, Matrix.Translation(center + Vector(offset)) @ rotation)

    # The palm is part of the continuous arm surface in figure.py.
    for digit in range(4):
        x = side * (0.034 - digit * 0.023)
        curve = bpy.data.curves.new("Finger", "CURVE")
        curve.dimensions = "3D"
        curve.bevel_depth = 0.0118
        curve.bevel_resolution = 1 if web else 3
        if web:
            curve.resolution_u = 2
        curve.use_fill_caps = True
        spline = curve.splines.new("BEZIER")
        tip = (0.018, 0.020, 0.017, 0.011)[digit]
        points = [
            (0.024, 0.008, 1),
            (0.021, -0.024, 1.03),
            (-0.006, -0.032, 1),
            (-0.026, -0.015, 0.96),
            (-0.025, tip - 0.009, 0.87),
            (-0.021, tip, 0.2),
        ]
        if opened:
            length = (0.088, 0.095, 0.088, 0.072)[digit]
            points = [(-0.004, 0.016, 1), (-0.009, 0.001, 1.02),
                      (-0.011, -length * 0.36, 0.93), (-0.013, -length * 0.68, 0.86),
                      (-0.015, -length * 0.93, 0.79), (-0.016, -length, 0.25)]
        spline.bezier_points.add(len(points) - 1)
        for point, (y, z, radius) in zip(spline.bezier_points, points):
            spread = (x + side * 0.002) * max(0, -z) * 5.7 if opened else 0
            point.co = (x + spread, y, z)
            point.radius = radius
            point.handle_left_type = point.handle_right_type = "AUTO"
        finger = bpy.data.objects.new("Finger", curve)
        bpy.context.collection.objects.link(finger)
        curve.materials.append(skin)
        place(finger, (0, 0, 0))
    bpy.ops.mesh.primitive_uv_sphere_add(radius=1, segments=10 if web else 32, ring_count=6 if web else 16)
    thumb = bpy.context.object
    thumb.data.materials.append(skin)
    if opened:
        place(thumb, (side * 0.053, -0.009, 0.011),
              Matrix.Rotation(-side * 0.914, 4, "Y") @ Matrix.Rotation(-0.137, 4, "X"))
        thumb.scale = (0.016, 0.014, 0.047)
    else:
        place(thumb, (side * 0.026, -0.018, 0.026),
              Matrix.Rotation(side * 0.68, 4, "Y") @ Matrix.Rotation(-0.81, 4, "X"))
        thumb.scale = (0.017, 0.016, 0.041)
    bpy.ops.object.shade_smooth()


def _finish(obj, label, material, transform, bevel, smooth=False):
    obj.name = label
    obj.data.materials.append(material)
    if bevel:
        chamfer = obj.modifiers.new("Chamfer", "BEVEL")
        chamfer.width = bevel
        chamfer.segments = 1
        obj.modifiers.new("Face normals", "WEIGHTED_NORMAL")
    for face in obj.data.polygons:
        face.use_smooth = smooth
    obj.matrix_world = transform
    return obj


def block(label, size, center, material, bevel=0.008):
    bpy.ops.mesh.primitive_cube_add(size=1)
    obj = bpy.context.object
    obj.data.transform(Matrix.Diagonal((*size, 1)))
    return _finish(obj, label, material, Matrix.Translation(center), bevel)


def rod(label, start, end, radius, material, vertices=12, bevel=0.003):
    start, end = Vector(start), Vector(end)
    bpy.ops.mesh.primitive_cylinder_add(vertices=vertices, radius=radius, depth=(end - start).length)
    obj = bpy.context.object
    turn = (end - start).to_track_quat("Z", "Y").to_matrix().to_4x4()
    return _finish(obj, label, material, Matrix.Translation((start + end) / 2) @ turn, bevel)


def _materials():
    return (matte("Rubber", (0.055, 0.056, 0.065, 1), rim=0.23),
            matte("Brushed steel", (0.235, 0.245, 0.265, 1)))


def bench():
    """Flat bench, pad along Y. Origin on the floor below the pad centre."""
    rubber, steel = _materials()
    parts = [block("Pad", (0.28, 1.16, 0.07), (0, 0, 0.405), rubber, 0.014),
             block("Rail", (0.07, 0.96, 0.045), (0, 0, 0.3475), steel)]
    for end in (-1, 1):
        parts.append(block("Post", (0.05, 0.05, 0.3), (0, end * 0.42, 0.175), steel))
        parts.append(block("Foot", (0.44, 0.06, 0.035), (0, end * 0.42, 0.0175), steel))
    return parts


def kettlebell():
    """Cast bell hanging below a lateral handle. Origin at the grip centre."""
    iron, _ = _materials()
    bpy.ops.mesh.primitive_uv_sphere_add(radius=1, segments=20, ring_count=12)
    bell = bpy.context.object
    bell.data.transform(Matrix.Diagonal((0.106, 0.106, 0.1, 1)))
    parts = [_finish(bell, "Bell", iron, Matrix.Translation((0, 0, -0.2)), None, smooth=True)]
    bpy.ops.mesh.primitive_cylinder_add(vertices=20, radius=0.07, depth=0.012)
    parts.append(_finish(bpy.context.object, "Base", iron, Matrix.Translation((0, 0, -0.296)), 0.004))
    curve = bpy.data.curves.new("Handle", "CURVE")
    curve.dimensions = "3D"
    curve.bevel_depth = 0.0165
    curve.bevel_resolution = 1
    curve.resolution_u = 3
    curve.use_fill_caps = True
    spline = curve.splines.new("BEZIER")
    points = [(-0.07, -0.15), (-0.104, -0.07), (-0.092, -0.012), (-0.05, 0), (0.05, 0),
              (0.092, -0.012), (0.104, -0.07), (0.07, -0.15)]
    spline.bezier_points.add(len(points) - 1)
    for point, (x, z) in zip(spline.bezier_points, points):
        point.co = (x, 0, z)
        point.handle_left_type = point.handle_right_type = "AUTO"
    handle = bpy.data.objects.new("Handle", curve)
    bpy.context.collection.objects.link(handle)
    curve.materials.append(iron)
    parts.append(handle)
    return parts


def lat_bar():
    """Straight lat bar on a cable that leaves the top of the frame. Origin at the bar centre."""
    rubber, steel = _materials()
    parts = [rod("Bar", (-0.6, 0, 0), (0.6, 0, 0), 0.0135, steel)]
    for end in (-1, 1):
        parts.append(rod("Grip", (end * 0.3, 0, 0), (end * 0.56, 0, 0), 0.018, rubber))
    parts.append(rod("Clip", (0, 0, 0), (0, 0, 0.07), 0.011, steel, 8))
    parts.append(rod("Cable", (0, 0, 0.07), (0, 0, 1.6), 0.0045, steel, 6, None))
    return parts


def pulldown_seat():
    """Seat and thigh rollers of a pulldown station. Origin on the floor below the seat."""
    rubber, steel = _materials()
    # Fit the seated skin and the sloping tops of the thighs just above the knees.
    pad_y, pad_z = -0.27, 0.667
    column = pad_z + 0.025
    parts = [block("Base", (0.12, 0.9, 0.035), (0, -0.2, 0.0175), steel),
             block("Post", (0.06, 0.06, 0.34), (0, 0, 0.205), steel),
             block("Seat", (0.38, 0.36, 0.07), (0, 0, 0.41), rubber, 0.014),
             block("Column", (0.05, 0.05, column), (0, -0.56, column / 2), steel),
             rod("Arm", (0, -0.56, pad_z), (0, pad_y, pad_z), 0.02, steel, 8)]
    for end in (-1, 1):
        parts.append(rod("Roller", (end * 0.035, pad_y, pad_z), (end * 0.24, pad_y, pad_z),
                         0.052, rubber, 14))
    return parts


# Props built from their own geometry rather than with the hands. Each
# returns parts centred at the grip or bar midpoint, or on the floor below
# static furniture. Parts named "Cable" leave the frame and never count
# toward the camera framing.
PROPS = {"bench": bench, "kettlebell": kettlebell, "lat-bar": lat_bar,
         "pulldown-seat": pulldown_seat}


# The heel contact solver uses the same profile and toe-out as the mesh.
SHOE_YAW = 0.16
SHOE_PROFILE = [
    (0, 0, -0.056, 0.054, 0.137),
    (0.012, 0, -0.056, 0.059, 0.143),
    (0.029, 0, -0.056, 0.059, 0.143),
    (0.047, 0, -0.056, 0.056, 0.134),
    (0.064, 0, -0.037, 0.052, 0.11),
    (0.098, 0, -0.004, 0.047, 0.071),
    (0.112, 0, 0.007, 0.042, 0.052),
]


def equip(rig, web=False):
    """Rigid parts of the mannequin. Hand-held loads are separate props."""
    skin = matte("Hands", (0.026, 0.026, 0.032, 1))
    rubber = matte("Rubber", (0.055, 0.056, 0.065, 1), rim=0.23)
    for side in (-1, 1):
        grip(rig, side, skin, web)
        vertices, faces = [], []
        loft(vertices, faces, SHOE_PROFILE, count=16 if web else 40)
        shoe = surface("Trainer", vertices, faces, rubber)
        attach(
            shoe,
            rig,
            f"foot{side}",
            Matrix.Translation((side * 0.128, 0, 0))
            @ Matrix.Rotation(SHOE_YAW * side, 4, "Z"),
        )
