"""Encode station components and include their swept volume in camera fitting."""

from itertools import product
import numpy as np
from mathutils import Vector


def xyz(v, decimals=5):
    return [round(x, decimals) + 0 for x in v]


def append_rotation(samples, matrix):
    """Pack the shortest turn between neighbours, including through 180 degrees."""
    q = matrix.to_quaternion()
    key = tuple(round(v * 32767) for v in (q.x, q.y, q.z, q.w))
    if samples and sum(a * b for a, b in zip(samples[-1], key)) < 0:
        key = tuple(-v for v in key)
    samples.append(key)


def encode_parts(frames, up):
    parts = []
    bounds = []

    def anchor(column, key):
        points = [part[key] for part in column]
        joint = points[0].joint
        assert all(p.joint == joint for p in points)
        if joint:
            offsets = [f.pose.delta[joint].transposed() @ (p.position - f.pose.head(joint))
                       for f, p in zip(frames, points)]
            assert max((offset - offsets[0]).length for offset in offsets) < 0.0001, joint
            return dict(joint=joint, point=xyz(up @ offsets[0]))
        if max((p.position - points[0].position).length for p in points) < 0.0001:
            return dict(point=xyz(up @ points[0].position))
        return dict(path=[[round(x * 1000) for x in up @ p.position] for p in points])

    for column in zip(*(frame.parts for frame in frames), strict=True):
        first = column[0]
        kind = first["shape"]
        part = dict(shape=kind, finish=first["finish"], a=anchor(column, "a"))
        assert all(p["shape"] == kind and p["finish"] == first["finish"] for p in column)
        if kind == "tube":
            radius = first["radius"]
            assert all(p["radius"] == radius for p in column)
            part.update(radius=radius, b=anchor(column, "b"))
            if "via" in first:
                part["via"] = []
                for points in zip(*(p["via"] for p in column), strict=True):
                    part["via"].append(anchor([{"knot": pt} for pt in points], "knot"))
                    center = np.array([up @ pt.position for pt in points])
                    bounds.extend([center + radius, center - radius])
            for end in ("a", "b"):
                axis = np.array([up @ (p["a"].position - p["b"].position).normalized() for p in column])
                # A disk does not extend past its flat end along the barrel.
                extent = radius * np.sqrt(np.maximum(0, 1 - axis * axis))
                center = np.array([up @ p[end].position for p in column])
                bounds.extend([center + extent, center - extent])
        else:
            turn = first["turn"]
            assert all(p["size"] == first["size"] for p in column)
            moving = any(p["turn"] != turn for p in column)
            x, y, z = first["size"]
            part["size"] = xyz((x, z, y))
            q = (up @ turn @ up.transposed()).to_quaternion()
            if moving:
                part["swivel"] = []
                for pose in column:
                    append_rotation(part["swivel"], up @ pose["turn"] @ up.transposed())
            elif q.angle > 1e-6:
                part["rotation"] = xyz((q.x, q.y, q.z, q.w), 6)
            scale = 0.5 if kind == "box" else 1.13 if kind == "ring" else 1
            center = np.array([up @ p["a"].position for p in column])
            for signs in product((-1, 1), repeat=3):
                corners = Vector([v * s * scale for v, s in zip((x, y, z), signs)])
                if kind == "dome":
                    corners.z = max(0, corners.z)
                if kind == "ring":
                    corners.y *= 0.13
                if moving:
                    displacements = [up @ p["turn"] @ corners for p in column]
                    bounds.append(center + np.array(displacements))
                else:
                    bounds.append(center + np.array(up @ turn @ corners))
        parts.append(part)
    return parts, bounds
