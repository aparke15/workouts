"""Contact helpers for the floor core and burpee movements.

Everything here builds on `pose.py`; the shared rig, shoulders and props are
untouched. Trunk contact is solved from the mannequin's own rest skin, blended
with dual quaternions like the viewer, so the body rests on the floor instead
of on a hand-tuned bone height. Straight-arm planks follow the push-up's hand
convention: vertical fists on the knuckles, palms facing each other.
"""

import math

import bpy
import numpy as np
from mathutils import Quaternion, Vector

from pose import Pose, rotation, solve, toe

FIST = 0.044  # grip centre above the floor with the knuckles down, as in the push-up
WRIST = 0.085  # wrist above the grip centre in a vertical fist
TUCK = rotation("X", 78)  # shoes tucked onto the toes
SUPINE = rotation("X", -90)  # chest up, head toward +Y


def monotone(keys, x):
    """Cubic through (x, value) keys that never overshoots them (Fritsch-Carlson)."""
    if x <= keys[0][0]:
        return keys[0][1]
    if x >= keys[-1][0]:
        return keys[-1][1]
    slopes = [(b[1] - a[1]) / (b[0] - a[0]) for a, b in zip(keys, keys[1:])]
    tangents = [0.0]
    for a, b in zip(slopes, slopes[1:]):
        tangents.append(2 * a * b / (a + b) if a * b > 0 else 0.0)
    tangents.append(0.0)
    i = next(k for k in range(len(slopes)) if x <= keys[k + 1][0])
    h = keys[i + 1][0] - keys[i][0]
    t = (x - keys[i][0]) / h
    return ((2 * t ** 3 - 3 * t * t + 1) * keys[i][1] + (t ** 3 - 2 * t * t + t) * h * tangents[i]
            + (3 * t * t - 2 * t ** 3) * keys[i + 1][1] + (t ** 3 - t * t) * h * tangents[i + 1])


class Skin:
    """Rest skin of the web mannequin with its one or two bone weights."""

    def __init__(self, rig):
        body = next(o for o in bpy.data.objects if o.type == "MESH"
                    and any(m.type == "ARMATURE" and m.object == rig for m in o.modifiers))
        names = [group.name for group in body.vertex_groups]
        count = len(body.data.vertices)
        self.rest = np.empty((count, 3))
        self.weights = {name: np.zeros(count) for name in names}
        for i, vertex in enumerate(body.data.vertices):
            self.rest[i] = vertex.co
            for group in vertex.groups:
                self.weights[names[group.group]][i] = group.weight
        self.names = names
        self.owner = np.stack([self.weights[name] for name in names]).argmax(0)

    def posed(self, pose):
        real = np.zeros((len(self.rest), 4))  # w, x, y, z
        dual = np.zeros_like(real)
        base = {name: pose.delta[name].to_quaternion() for name in self.weights}
        for name, weight in self.weights.items():
            turn = base[name]
            shift = pose.head(name) - pose.delta[name] @ pose.rest(name)
            half = Quaternion((0, *shift)) @ turn * 0.5
            # Each vertex blends one bone pair, aligned to its owner's hemisphere.
            sign = np.where(np.array([base[owner].dot(turn) < 0 for owner in self.names])[self.owner], -1, 1)
            amount = (weight * sign)[:, None]
            real += amount * np.array(turn)
            dual += amount * np.array(half)
        size = np.linalg.norm(real, axis=1, keepdims=True)
        real /= size
        dual /= size
        w, axis = real[:, :1], real[:, 1:]
        turned = self.rest + 2 * np.cross(axis, np.cross(axis, self.rest) + w * self.rest)
        return turned + 2 * (w * dual[:, 1:] - dual[:, :1] * axis + np.cross(axis, dual[:, 1:]))


_skins = {}


def lowest(pose, parts):
    """Height of the lowest skin point owned by the named bones."""
    key = pose.rig.as_pointer()
    if key not in _skins:
        _skins[key] = Skin(pose.rig)
    skin = _skins[key]
    return float(skin.posed(pose)[np.isin(np.array(skin.names)[skin.owner], parts), 2].min())


def settle(pose, parts=("pelvis", "spine"), sink=0.002):
    """Raise or lower the whole figure until the named parts just press into the floor."""
    pose.root.z -= lowest(pose, parts) + sink


def curl(rig, tilt, lift, nod=0):
    """A supine trunk, in degrees.

    `tilt` rolls the pelvis back to press the lumbar down, `lift` is the rib
    cage above horizontal and `nod` tucks the chin beyond the ribs.
    """
    pose = Pose(rig)
    pose.turn(rotation("X", -tilt) @ SUPINE)
    pose.bend("spine", rotation("X", tilt + lift))
    pose.bend("head", rotation("X", nod))
    return pose


def knuckles(pose, side, grip, elbow=None):
    """Plant a vertical fist on its knuckles at a floor grip point."""
    pose.hold(side, grip, (0, 0, -1), (-side, 0, 0), elbow or (side * 0.35, 1, 0.1))


class HighPlank:
    """A straight-arm plank on planted knuckles and tucked toes.

    The shoulders sit above the wrists and the legs continue the trunk's line.
    `hands` and `feet` are half-widths in metres, `reach` and `extension` the
    straightness of the arms and legs.
    """

    def __init__(self, rig, hands, feet, hands_y=0.0, reach=0.985, extension=0.9965):
        self.rig = rig
        rest = Pose(rig)
        arm = (rest.length("arm1", "forearm1") + rest.length("forearm1", "hand1")) * reach
        leg = (rest.length("thigh1", "shin1") + rest.length("shin1", "foot1")) * extension
        spread = hands - rest.rest("arm1").x
        self.shoulders = Vector((0, hands_y, FIST + WRIST + math.sqrt(arm ** 2 - spread ** 2)))
        self.grips = {side: Vector((side * hands, hands_y, FIST)) for side in (-1, 1)}
        # The tucked shoe and its toe contact fix the ankle.
        sole = {side: TUCK @ (toe(side) - rest.rest(f"foot{side}")) for side in (-1, 1)}

        def stride(incline):
            """How far behind the hips a straight leg reaches the ankle, and the drop to it."""
            hip = self.trunk(incline).head("thigh1")
            drop = hip.z + sole[1].z
            across = feet - sole[1].x - hip.x
            return hip.y, math.sqrt(leg ** 2 - drop ** 2 - across ** 2), drop

        def sag(incline):
            _, back, drop = stride(incline)
            return math.degrees(math.atan2(drop, back)) - incline

        self.incline = solve(sag, 4, 40)
        hip_y, back, _ = stride(self.incline)
        self.contacts = {side: Vector((side * feet, hip_y + back + sole[side].y, 0)) for side in (-1, 1)}
        self.ankles = {side: self.contacts[side] - sole[side] for side in (-1, 1)}

    def trunk(self, incline, shoulders=None):
        """The trunk alone, `incline` degrees head-up, hung from the shoulder midpoint."""
        pose = Pose(self.rig)
        pose.turn(rotation("X", 90 - incline))
        middle = (pose.rest("arm1") + pose.rest("arm-1")) / 2
        pose.place("spine", middle, self.shoulders if shoulders is None else shoulders)
        return pose

    def legs(self, pose, sides=(-1, 1)):
        for side in sides:
            pose.leg(side, self.ankles[side], (0, 0.15, -1), TUCK)

    def arms(self, pose, sides=(-1, 1)):
        for side in sides:
            knuckles(pose, side, self.grips[side])
