"""Seated contact helpers. Dimensions are in metres in armature space."""
import math

from mathutils import Vector
from core_pose import settle
from equipment import SHOE_PROFILE, SHOE_YAW
from pose import Pose, solve
from .common import rx, ry, rz


def shoe(turn, s):
    """Undo the toe-out built into the mesh before placing it on the mat."""
    return turn @ rz(-s * math.degrees(SHOE_YAW))


def sole_height(turn):
    """Vertical support of the tilted elliptical rings of the trainer."""
    x, y, z = turn[2]
    return max(math.hypot(x * width, y * depth) - (x * cx + y * cy + z * (level - 0.09))
               for level, cx, cy, width, depth in SHOE_PROFILE)


def seat(rig, legs, *, hinge=0, yaw=0, curve=0, twist=0, nod=0, offset=0):
    """Seat the glutes on the mat, then replant the feet at the new height."""
    p = Pose(rig)
    pelvis = rz(yaw) @ rx(hinge)
    p.turn(pelvis)
    p.hips((offset, 0, 0.113))
    chest = rz(yaw) @ rx(hinge + curve) @ rz(twist)
    p.bend("spine", chest @ pelvis.transposed())
    p.bend("head", chest @ rx(nod) @ chest.transposed())
    legs(p)
    # Replanting the heels changes where the thigh touches the mat.
    # A second pass keeps that contact within a millimetre in a deep fold.
    for _ in range(2):
        settle(p, ("pelvis", "thigh1", "thigh-1"), sink=0.0003)
        legs(p)
    return p


def plant_shoulder(p, s, target, *, relaxed=False):
    # Depress each shoulder just enough to plant both hands. The torso
    # is rotated, so a symmetric arm angle cannot reach both contacts.
    def gap(angle):
        p.delta[f"scapula{s}"] = p.delta["spine"] @ ry(-s * angle)
        return (p.head(f"arm{s}") - target).length - 0.597

    if relaxed and gap(-12) < 0:
        return
    gap(solve(gap, -35, 20))


def reach(p, s, target, direction, palm, *, elbow=None, roll=52):
    shoulder = p.head(f"arm{s}")
    delta = Vector(target) - shoulder
    wrist = shoulder + delta.normalized() * min(delta.length, 0.598)
    p.hold(s, None, direction, palm, elbow or (s * 0.75, 1, -0.16),
           wrist=wrist, forearm_roll=s * roll)
