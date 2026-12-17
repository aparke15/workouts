"""Low-poly conditioning equipment. Reuse unit meshes inside each GLB.

The athlete carries the level pedals, carriage and grip via ordinary v2
attachments. Independent mechanisms are glTF nodes, with one LINEAR clip
spanning one cycle of the body track. All distances below are Blender metres.
"""

import math
from itertools import product

import numpy as np

from exercises import elliptical as cross, jump_rope as rope, rowing_machine as row
from exercises import stair_climber as stairs, stationary_bike as bike, treadmill as run
from exercises.conditioning import SIDES

GRAPHITE = (39, 47, 60, 255)
ALLOY = (158, 171, 184, 255)
TREAD = (77, 91, 108, 255)
TRIM = (81, 166, 177, 255)


def point(x, y, z):
    return [round(v, 6) + 0 for v in (x, z, -y)]


def tilt(degrees):
    angle = math.radians(degrees) / 2
    return [round(math.sin(angle), 7), 0, 0, round(math.cos(angle), 7)]


def prism(n):
    """Flat-shaded unit box or wheel, axle along X."""
    ring = [(0.5, 0.5), (-0.5, 0.5), (-0.5, -0.5), (0.5, -0.5)] if n == 4 else [
        (0.5 * math.cos(i * math.tau / n), 0.5 * math.sin(i * math.tau / n)) for i in range(n)]
    vertices, normals, indices = [], [], []
    for side in SIDES:
        start = len(vertices)
        vertices.extend(point(side * 0.5, y, z) for y, z in ring[::side])
        normals.extend([(side, 0, 0)] * n)
        for i in range(1, n - 1):
            indices.extend([start, start + i, start + i + 1])
    for i, (y, z) in enumerate(ring):
        a, b = ring[(i + 1) % n]
        length = math.hypot(b - z, y - a)
        j = len(vertices)
        vertices.extend([point(-0.5, y, z), point(-0.5, a, b), point(0.5, a, b), point(0.5, y, z)])
        normals.extend([point(0, (b - z) / length, (y - a) / length)] * 4)
        indices.extend([j, j + 1, j + 2, j, j + 2, j + 3])
    return vertices, normals, indices


class Assembly:
    def __init__(self, glb):
        self.glb = glb
        glb.doc["meshes"] = []
        self.geometry = {}
        self.meshes = {}
        self.times = {}
        self.bounds = []

    def mesh(self, shape, color):
        if (shape, color) in self.meshes:
            return self.meshes[shape, color]
        g = self.glb
        if shape not in self.geometry:
            pos, normals, indices = cord() if shape == "cord" else prism(shape)
            positions = g.buffer(np.rint(np.array(pos) * 32767), "<i2", "VEC3", True, True)
            normals = g.buffer(np.rint(np.array(normals) * 127), "b", "VEC3", True)
            self.geometry[shape] = positions, normals, g.buffer(indices, "<u2", "SCALAR"), len(pos)
        positions, normals, indices, count = self.geometry[shape]
        attrs = dict(POSITION=positions, NORMAL=normals, COLOR_0=g.buffer([color] * count, "B", "VEC4", True))
        index = len(g.doc["meshes"])
        self.meshes[shape, color] = index
        g.doc["meshes"].append(dict(primitives=[dict(attributes=attrs, indices=indices)]))
        return index

    def node(self, center, parent=None, name=None):
        g = self.glb
        index = len(g.nodes)
        g.nodes.append(dict(translation=point(*center)))
        if name:
            g.nodes[index]["name"] = name
        if parent is None:
            g.doc["scenes"][0]["nodes"].append(index)
        else:
            g.nodes[parent].setdefault("children", []).append(index)
        return index

    def part(self, center, size, color=GRAPHITE, angle=0, shape=4, parent=None):
        index = self.node(center, parent)
        node = self.glb.nodes[index]
        node.update(mesh=self.mesh(shape, color), scale=[abs(v) for v in point(*size)])
        if angle:
            node["rotation"] = tilt(angle)
        if parent is None:
            # Additional swept bounds for moving assemblies are supplied below.
            a = math.radians(angle)
            for dx, dy, dz in product(*[(-d / 2, d / 2) for d in size]):
                self.bounds.append(point(center[0] + dx, center[1] + dy * math.cos(a) - dz * math.sin(a),
                                         center[2] + dz * math.cos(a) + dy * math.sin(a)))
        return index

    def beam(self, x, start, end, width, color=ALLOY):
        y, z = start
        dy, dz = end[0] - y, end[1] - z
        return self.part((x, y + dy / 2, z + dz / 2), (width, width, math.hypot(dy, dz)),
                         color, math.degrees(math.atan2(-dy, dz)))

    def animate(self, node, path, values):
        g = self.glb
        # Channel names are unique within this equipment instance.
        g.nodes[node].setdefault("name", f"part{node}")
        animation = g.doc.setdefault("animations", [dict(channels=[], samplers=[])])[0]
        count = len(values)
        if count not in self.times:
            times = g.buffer(np.linspace(0, 1, count), "<f4", "SCALAR")
            g.accessors[times].update(min=[0], max=[1])
            self.times[count] = times
        output = g.buffer(values, "<f4", "VEC4" if path == "rotation" else "VEC3")
        animation["channels"].append(dict(sampler=len(animation["samplers"]), target=dict(node=node, path=path)))
        animation["samplers"].append(dict(input=self.times[count], output=output))


def assemble(glb, build):
    parts = Assembly(glb)
    build(parts)
    return np.array(parts.bounds)


def cord():
    """Continuous squared cord with a wide, shallow bight under both toes."""
    vertices, normals, indices = [], [], []
    # Open the sides out around the arms and keep the middle 30 cm almost flat.
    path = [(0, rope.CORD_RADIUS), (0.14, rope.CORD_RADIUS), (0.24, 0.943),
            (0.322, 0.895), (0.394, 0.798), (0.441, 0.643), (0.462, 0.452),
            (0.461, 0.255), (0.444, 0.11), (0.409, rope.WRIST_RADIUS)]
    path = [(-x, r) for x, r in path[:0:-1]] + path
    for i, (x, r) in enumerate(path):
        a, b = path[max(i - 1, 0)]
        c, d = path[min(i + 1, len(path) - 1)]
        angle = math.atan2(d - b, c - a)
        for j in range(4):
            u, v = math.cos(j * math.pi / 2), math.sin(j * math.pi / 2)
            normal = point(u * math.sin(angle), v, u * math.cos(angle))
            normals.append(normal)
            vertices.append(np.array(point(x, 0, -r)) + 0.009 * np.array(normal))
            if i:
                k, n = 4 * i + j, 4 * i + (j + 1) % 4
                indices.extend([k - 4, k, n, k - 4, n, n - 4])
    return vertices, normals, indices


def skipping_rope(p):
    pivot = p.node((0, rope.AXIS_Y, rope.AXIS_Z), name="ropeAxle")
    p.part((0, 0, 0), (1, 1, 1), TRIM, shape="cord", parent=pivot)
    for side in SIDES:
        p.part((side * 0.34, 0, -rope.WRIST_RADIUS), (0.16, 0.034, 0.034), GRAPHITE, parent=pivot)
        p.part((side * 0.406, 0, -rope.WRIST_RADIUS), (0.027, 0.044, 0.044), TRIM, parent=pivot)
    p.animate(pivot, "rotation", [tilt(i * 90) for i in range(5)])
    for i in range(4):
        a = i * math.pi / 2
        r = rope.CORD_RADIUS + 0.009
        p.bounds.append(point(0.14, rope.AXIS_Y + r * math.sin(a), rope.AXIS_Z - r * math.cos(a)))


def console(p, y, z, width=0.32):
    p.part((0, y, z), (width, 0.056, 0.218), GRAPHITE, 30)
    p.part((0, y + 0.028, z + 0.028), (width * 0.79, 0.012, 0.116), TREAD, 30)
    p.part((0, y + 0.065, z - 0.046), (width * 0.39, 0.012, 0.022), TRIM, 30)


def running_deck(p):
    p.part((0, 0, run.DECK / 2), (0.72, 1.86, run.DECK), GRAPHITE)
    p.part((0, -0.85, 0.175), (0.73, 0.19, 0.12), TREAD)
    for side in SIDES:
        x = side * 0.341
        p.part((x, 0, 0.147), (0.075, 1.86, 0.046), ALLOY)
        p.beam(x, (-0.805, 0.17), (-0.706, 1.25), 0.065)
        p.part((x, -0.542, 1.042), (0.049, 0.374, 0.05))
    p.part((0, -0.7, 1.224), (0.743, 0.104, 0.092), TREAD)
    console(p, -0.72, 1.36, 0.49)
    # Short dashes by both edges of the belt give a speed reference. The
    # leading/trailing pair exchange under the motor cover and end cap.
    p.part((0, 0.854, 0.148), (0.62, 0.152, 0.018), TREAD)
    belt = [point(0, -0.805 + i * run.TRAVEL / 8, run.DECK) for i in range(10)]
    belt += [point(0, 0.815, 0.11), point(0, -0.805, 0.11)]
    for i in range(len(belt)):
        stripe = p.node((0, 0, 0))
        for side in SIDES:
            p.part((side * 0.276, 0, 0), (0.028, 0.06, 0.003), ALLOY, parent=stripe)
        p.animate(stripe, "translation", [belt[(i + j) % len(belt)] for j in range(9)])


def base(p, front, back):
    p.part((0, (front + back) / 2, 0.078), (0.086, back - front, 0.068), TREAD)
    for y in (front, back):
        p.part((0, y, 0.034), (0.52, 0.082, 0.068))


def cycle_frame(p):
    base(p, -0.65, 0.34)
    p.beam(0, (-0.51, 0.08), (0.194, 0.923), 0.06)
    p.beam(0, (0.29, 0.072), (-0.11, 0.65), 0.066, TREAD)
    p.beam(0, (-0.35, 0.342), (bike.GRIP_Y, bike.GRIP_Z), 0.063)
    # Support the hips on the wide rear of the saddle. Taper the nose
    # down and in so each descending thigh clears it and the seat post.
    p.part((0, 0.228, 0.936), (0.156, 0.09, 0.048))
    p.part((0, 0.179, 0.915), (0.09, 0.078, 0.035), angle=22)
    p.part((0, 0.141, 0.899), (0.036, 0.138, 0.03), angle=22)
    p.part((0, bike.GRIP_Y, bike.GRIP_Z), (0.659, 0.042, 0.042))
    p.part((0, -0.518, 0.336), (0.105, 0.458, 0.458), TREAD, shape=12)
    p.part((0, -0.518, 0.336), (0.111, 0.34, 0.34), ALLOY, shape=12)
    p.part((0, -0.518, 0.336), (0.117, 0.299, 0.299), GRAPHITE, shape=12)
    p.part((0, -0.329, 0.326), (0.108, 0.459, 0.114))
    p.part((0, bike.AXLE_Y, bike.AXLE_Z), (0.118, 0.218, 0.218), TREAD, shape=12)
    axle = p.node((0, bike.AXLE_Y, bike.AXLE_Z))
    for side in SIDES:
        p.part((side * 0.063, 0, side * bike.RADIUS / 2), (0.021, 0.038, 0.189), ALLOY, parent=axle)
    p.animate(axle, "rotation", [tilt(i * 90) for i in range(5)])


def cycle_pedal(p):
    p.part((0, 0, 0), (0.131, 0.1, 0.032))
    p.part((0, 0, 0), (0.148, 0.019, 0.019), ALLOY)


def rowing_erg(p):
    base(p, -0.65, 0.96)
    # The carriage rides 54 mm below the seat surface.
    p.part((0, 0.476, row.SEAT_Z - 0.08), (0.091, 1.14, 0.052), ALLOY)
    p.part((0, 0.964, 0.19), (0.074, 0.072, 0.26))
    p.beam(0, (-0.595, 0.487), (0, 0.31), 0.098)
    p.beam(0, (-0.152, 0.08), (0, 0.36), 0.082)
    p.part((0, -0.65, 0.421), (0.137, 0.62, 0.62), GRAPHITE, shape=12)
    p.part((0, -0.65, 0.421), (0.145, 0.562, 0.562), ALLOY, shape=12)
    p.part((0, -0.65, 0.421), (0.151, 0.514, 0.514), TREAD, shape=12)
    p.part((0, -0.65, 0.421), (0.17, 0.144, 0.144), GRAPHITE, shape=12)
    p.beam(0, (-0.65, 0.1), (-0.587, 1.102), 0.058)
    console(p, -0.59, 1.122, 0.225)
    p.part((0, -0.57, row.GRIP_Z), (0.082, 0.146, 0.074))
    p.part((0, -0.104, 0.162), (0.36, 0.06, 0.06), ALLOY)
    # Heel cups, raked boards and straps over the balls of the feet.
    angle = math.radians(row.BOARD)
    for side in SIDES:
        def board(y, z, size, color):
            p.part((side * 0.133, y * math.cos(angle) - z * math.sin(angle),
                    row.ANKLE_Z + y * math.sin(angle) + z * math.cos(angle)), size, color, row.BOARD)
        board(-0.052, -0.108, (0.15, 0.343, 0.036), GRAPHITE)
        board(0.097, -0.059, (0.15, 0.026, 0.074), TREAD)
        board(-0.107, -0.021, (0.144, 0.056, 0.016), ALLOY)
        for edge in SIDES:
            p.part((side * 0.133 + edge * 0.065, -0.12, 0.255),
                   (0.014, 0.056, 0.082), ALLOY, row.BOARD)
    # The exposed chain follows the handle at every body sample.
    chain = p.node((0, -0.56, row.GRIP_Z))
    p.part((0, 0.5, 0), (0.01, 1, 0.01), ALLOY, parent=chain)
    p.animate(chain, "scale", [[1, 1, round(row.stroke(i / row.FRAMES)[2] + 0.56, 5)]
                               for i in range(row.FRAMES + 1)])


def sliding_seat(p):
    p.part((0, 0, -0.017), (0.311, 0.225, 0.034))
    p.part((0, 0, -0.044), (0.125, 0.177, 0.022), TREAD)


def row_grip(p):
    p.part((0, 0, 0), (0.609, 0.035, 0.035))
    p.part((0, 0, 0), (0.23, 0.04, 0.04), ALLOY)


def stepmill(p):
    x, rail = 0.32, stairs.RAIL_X
    # A short hood covers the returning tread. Leave the frame open below
    # it so the risers and the lead shoe are visible from a three-quarter view.
    p.part((0, -0.459, 0.635), (0.61, 0.171, 0.232), GRAPHITE)
    p.part((0, -0.459, 0.747), (0.614, 0.174, 0.021), TREAD)
    p.part((0, -0.545, 0.629), (0.38, 0.014, 0.024), TRIM)
    p.beam(0, (-0.468, 0.658), (-0.622, 1.601), 0.082)
    console(p, -0.622, 1.594, 0.347)
    p.part((0, -0.59, stairs.RAIL_Z), (2 * rail + 0.04, 0.046, 0.046), ALLOY)
    # Keep the upper rails outside the elbows. Bridge back to the narrower
    # stair frame behind the arms and bring the grips in to the palms.
    inner = stairs.GRIP_X - 0.077
    for side in SIDES:
        p.part((side * x, -0.088, 0.05), (0.086, 1.45, 0.1))
        p.beam(side * x, (-0.601, 0.05), (-0.475, 0.64), 0.071)
        p.beam(side * x, (0.594, 0.046), (-0.475, 0.64), 0.075, TREAD)
        p.beam(side * x, (0.433, 0.158), (0.18, stairs.RAIL_Z), 0.046)
        p.part((side * (x + rail) / 2, 0.18, stairs.RAIL_Z), (rail - x, 0.044, 0.044), ALLOY)
        p.part((side * rail, -0.201, stairs.RAIL_Z), (0.044, 0.806, 0.044))
        p.part((side * (inner + rail) / 2, stairs.GRIP_Y, stairs.RAIL_Z), (rail - inner, 0.036, 0.036), TREAD)
    p.part((0, -0.477, 0.598), (2 * x, 0.082, 0.088), ALLOY)
    # Clip the emerging and disappearing treads at the edges of the housing.
    # The return pass has zero height and depth so no faces cross the open frame.
    run, rise = stairs.RUN, stairs.RISE
    front = stairs.LAND_Y - 0.055 - run / 2
    for i in range(6):
        tread = p.node((0, 0, 0))
        p.part((0, 0, -0.5), (0.58, 1, 1), GRAPHITE, parent=tread)
        p.part((0, 0, -0.064), (0.594, 1, 0.128), ALLOY, parent=tread)
        p.part((0, -0.031, -0.055), (0.565, 0.918, 0.114), TREAD, parent=tread)
        positions, scales = [], []
        for j in range(3):
            q = (i + j) % 6
            if q >= 4:
                positions.append(point(0, front + (3 * run if q == 4 else 0), 0 if q == 4 else stairs.LAND_Z + rise))
                scales.append([1, 0, 0])
                continue
            start, end = max(q - 1, 0), min(q, 3)
            z = stairs.LAND_Z + (1 - q) * rise
            positions.append(point(0, front + run * (start + end) / 2, z))
            scales.append([1, rise, run * (end - start)])
        p.animate(tread, "translation", positions)
        p.animate(tread, "scale", scales)


def cross_trainer(p):
    base(p, -0.697, 0.664)
    wheel = (0, 0.622, cross.HEIGHT - 0.018)
    p.part(wheel, (0.131, 0.408, 0.408), GRAPHITE, shape=12)
    p.part(wheel, (0.145, 0.347, 0.347), ALLOY, shape=12)
    p.part(wheel, (0.154, 0.308, 0.308), TREAD, shape=12)
    axle = p.node(wheel)
    p.animate(axle, "rotation", [tilt(i * 90) for i in range(5)])
    p.beam(0, (-0.67, 0.064), (-0.537, 1.316), 0.062)
    console(p, -0.535, 1.3)
    p.beam(0, (-0.584, cross.PIVOT_Z), (cross.PIVOT_Y, cross.PIVOT_Z), 0.068, TREAD)
    p.part((0, cross.PIVOT_Y, cross.PIVOT_Z), (0.608, 0.063, 0.063), TREAD)
    for side in SIDES:
        # The rear crank supplies the lift. A sliding sleeve takes up the
        # difference between crank radius and the longer horizontal stride.
        p.part((side * 0.091, 0, -side * cross.RISE / 2), (0.028, 0.04, 0.12), ALLOY, parent=axle)
        p.part((side * 0.117, 0, -side * cross.RISE), (0.078, 0.035, 0.035), ALLOY, parent=axle)
        link = p.node((side * 0.135, 0, 0))
        p.part((0, 0.5, 0), (0.042, 1, 0.036), TREAD, parent=link)
        positions, lengths = [], []
        for i in range(cross.FRAMES + 1):
            angle = math.tau * i / cross.FRAMES
            y = side * cross.STRIDE * math.sin(angle) + 0.105
            z = wheel[2] - side * cross.RISE * math.cos(angle)
            positions.append(point(side * 0.135, y, z))
            lengths.append([1, 1, round(wheel[1] + side * cross.RISE * math.sin(angle) - y, 5)])
        p.animate(link, "translation", positions)
        p.animate(link, "scale", lengths)
        # The rocker pin runs in the vertical slot at the nose of the footplate.
        pivot = p.node((side * 0.283, cross.PIVOT_Y, cross.PIVOT_Z))
        p.part((0, 0, -0.069), (0.034, 0.036, 1.261), ALLOY, parent=pivot)
        p.part((0, 0, cross.UPPER), (0.045, 0.045, 0.243), GRAPHITE, parent=pivot)
        p.part((-side * 0.072, 0, -cross.LOWER), (0.177, 0.043, 0.043), TREAD, parent=pivot)
        p.animate(pivot, "rotation", [tilt(side * math.degrees(cross.rocker(i / cross.FRAMES)))
                                      for i in range(cross.FRAMES + 1)])


def glide_plate(p):
    p.part((0, -0.055, -0.018), (0.17, 0.38, 0.036))
    p.part((0, -0.18, -0.048), (0.055, 0.56, 0.029), ALLOY)
    p.part((0, cross.PIVOT_Y, 0.043), (0.062, 0.056, 0.231), TREAD)


PROPS = {"skipping-rope": skipping_rope, "running-deck": running_deck, "cycle-frame": cycle_frame,
         "cycle-pedal": cycle_pedal, "rowing-erg": rowing_erg, "sliding-seat": sliding_seat,
         "row-grip": row_grip, "stepmill": stepmill, "cross-trainer": cross_trainer,
         "glide-plate": glide_plate}
