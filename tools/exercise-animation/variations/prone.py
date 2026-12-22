"""Prone extension and presses. Match the supporting surface at each contact."""
import math
from mathutils import Vector
from core_pose import settle
from pose import Pose, lerp
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .inversions import sole_at
from .tabletop import palm
from .side_lying import rest_side
from exercises.side_plank import lying


def stomach(rig, hips, ribs, head):
    p = Pose(rig)
    p.turn(rx(hips))
    p.bend("spine", rx(ribs - hips))
    p.bend("head", rx(head - ribs))
    p.hips((0, 0, 0.131))
    for s in SIDES:
        p.delta[f"thigh{s}"] = rx(88)
        p.delta[f"shin{s}"] = rx(86)
    settle(p, ("spine", "pelvis", "head", "thigh1", "thigh-1"), sink=0.00025)
    return p


def long_legs(p, lift=0, floating=0, end=0.826):
    """Keep the insteps in contact while the knees and hips rise."""
    hip = p.head("thigh1")
    z = -sole_at(146.5).z + floating
    high = lerp(0.082, (hip.z + z) / 2 - 0.013, lift) + 0.46 * floating * (1 - lift)
    upper = math.sqrt(p.length("thigh1", "shin1") ** 2 - 0.025 ** 2 - (hip.z - high) ** 2)
    lower = math.sqrt(p.length("shin1", "foot1") ** 2 - 0.019 ** 2 - (high - z) ** 2)
    p.root.y += end - upper - lower
    for s in SIDES:
        knee = Vector((s * 0.11, end - lower, high))
        foot = Vector((s * 0.129, end, z))
        axis = knee - (foot + p.head(f"thigh{s}")) / 2
        p.reach(f"thigh{s}", f"shin{s}", f"foot{s}", foot, axis, -Y, limit=0.99997)
        p.delta[f"foot{s}"] = rx(146.5 + 8 * floating) @ rz(-s * 9.17)


def backbend(rig, t, *, kind):
    d = stroke(t, True)
    up = kind == "up"
    if kind == "sphinx":
        p = stomach(rig, 85 - 4 * d, 72 - 16 * d, 51 - 24 * d)
        long_legs(p)
        for s in SIDES:
            sh = p.head(f"arm{s}")
            elbow = sh.copy()
            elbow.z = 0.078
            elbow.y += math.sqrt(p.length("arm1", "forearm1") ** 2 - (sh.z - elbow.z) ** 2)
            span = math.sqrt(p.length("forearm1", "hand1") ** 2 - 0.046 ** 2)
            wrist = elbow - Y * span - Z * 0.046
            palm(p, s, wrist, elbow - (sh + wrist) / 2, forearm_roll=s * 52)
    else:
        p = stomach(rig, 90 - (26 if up else 14) * d, 87 - (53 if up else 46) * d, 82 - 66 * d)
        p.root.z += 0.069 * d ** 1.48 if up else 0
        long_legs(p, lift=d if up else 0)
        for s in SIDES:
            wrist = (s * 0.295, -0.366 if up else -0.46, 0.032)
            palm(p, s, wrist, (s * 0.314, 1, 0.11), yaw=s * 4, forearm_roll=s * 54)
    return Frame(p, hands=SIDES)


def flying(rig, t, *, overhead=False):
    d = stroke(t, not overhead)
    p = stomach(rig, 89 - 4 * d, 87 - (14 if overhead else 24) * d, 87 - 23 * d)
    long_legs(p, floating=(0.183 if overhead else 0.243) * d)
    for s in SIDES:
        sh = p.head(f"arm{s}")
        high = 0.037 + (0.207 if overhead else 0.285) * d
        side = s * (0.239 if overhead else 0.274)
        along = math.sqrt(0.595 ** 2 - (side - sh.x) ** 2 - (high - sh.z) ** 2)
        direction = -1 if overhead else 1
        wrist = Vector((side, sh.y + along * direction, high))
        p.hold(s, None, (0, direction, 0.09 * d), -Z, (s * 0.81, 0.04, 1),
               wrist=wrist, forearm_roll=s * 57)
    return Frame(p, hands=SIDES)


def bow(rig, t):
    d = stroke(t, True)
    p = stomach(rig, 90 - 14 * d, 86 - 43 * d, 78 - 49 * d)
    for s in SIDES:
        p.delta[f"thigh{s}"] = rx(88 + 28 * d) @ ry(-s * 5)
        p.delta[f"shin{s}"] = rx(235 - 29 * d)
        p.delta[f"foot{s}"] = rx(260 - 22 * d) @ rz(-s * 9.17)
        target = p.head(f"foot{s}") + s * X * 0.058
        axis = target - p.head(f"arm{s}")
        p.hold(s, target, axis, -s * X, (s, -0.259, 0.56), forearm_roll=s * 53)
    return Frame(p, hands=SIDES)


def on_side(rig, t):
    d = stroke(t, True)
    f = rest_side(rig)
    f.open_hands = (1,)
    p = f.pose
    p.leg(-1, (0.097, 0.746, 0.061), (1, 0, 0.035), lying(0) @ rz(9.17))
    p.delta["thigh1"] = lying(0) @ rx(-9 + 13 * d)
    p.delta["shin1"] = lying(0) @ rx(96 + 55 * d)
    p.delta["foot1"] = lying(0) @ rx(131 + 51 * d) @ rz(-9.17)
    target = p.head("foot1") + Z * 0.059
    sh = p.head("arm1")
    axis = (target - sh).normalized()
    wrist = sh + axis * min(0.598, (target - sh).length - 0.084)
    p.hold(1, None, axis, -Z, (0, 0.4, 1), wrist=wrist, forearm_roll=37)
    return f


for name, kind, az in [
    ("sphinx pose", "sphinx", 119),
    ("cobra stretch", "cobra", 58),
    ("upward-facing dog", "up", 110),
]:
    add(name, backbend, kind=kind, loop=False, az=az, el=12, frames=81)
add("superman", flying, overhead=True, az=119, el=17)
add("locust pose", flying, loop=False, az=116, el=15, frames=75)
add("bow pose", bow, loop=False, az=113, el=13, frames=85)
add("lying quad stretch", on_side, side=1, loop=False, az=68, el=26, frames=78)
