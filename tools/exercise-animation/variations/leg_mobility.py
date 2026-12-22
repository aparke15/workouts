"""Lower-body mobility with planted heels and raised supports."""
import math

from mathutils import Vector
from pose import Pose
from squats_pose import Foot, trunk_lean
from . import add
from .calves import roll
from .common import Frame, SIDES, X, Y, Z, relaxed, rx, ry, rz, straight_wrist, stroke
from .inversions import sole_at
from .lunges import split
from .standing_core import waist
from hips_props import AXLE


def hands_on_hips(p):
    for s in SIDES:
        waist(p, s)
    return Frame(p, hands=SIDES)


def on_edge(rig, t):
    # Roll the sole over the rounded edge as the heel drops below the step.
    p = Pose(rig)
    f = Frame(p, hands=(1,))
    lift = stroke(t, True)
    high = 0.211
    f.item("calf-block", Z * high)
    f.box((0, 0, high / 2), (0.594, 0.253, high), "frame")
    end, turn = roll(8 - 26 * lift)
    ankle = end + Vector((0.076, 0, high))
    p.hips((0.012, ankle.y - 0.064, ankle.z + 0.824))
    p.leg(1, ankle, (0.124, -1, 0), turn @ rz(-9.17))
    p.delta["thigh-1"] = ry(11) @ rx(-6)
    p.delta["shin-1"] = rx(47)
    p.delta["foot-1"] = rx(55)
    f.rail(-0.51, -0.235, 1.853)
    straight_wrist(p, -1, (-0.51, -0.234, high + AXLE + 1.339), (-1, 0.2, -1), -X)
    relaxed(p, 1)
    return f


def ankles(rig, t, *, bench=False, wall=False):
    d = stroke(t, True)
    p = Pose(rig)
    if wall:
        y = -0.009 - 0.168 * d
        z = 0.09 + math.sqrt(0.83 ** 2 - (0.318 - y) ** 2 - 0.065 ** 2)
        trunk_lean(p, 15 + 9 * d, gaze=0.76)
        front, rear = -0.312, 0.318
    elif bench:
        y, z = -0.134 - 0.218 * d, 0.861 - 0.109 * d
        front, rear = -0.557, 0.091
        trunk_lean(p, 17 + 9 * d)
    else:
        y, z = -0.107 - 0.231 * d, 0.856 - 0.154 * d
        front, rear = -0.285, 0.152
        trunk_lean(p, 11 + 12 * d)
    p.hips((0, y, z))
    for s in SIDES:
        foot = Foot(rig, s, 0.15, -8)
        pitch = 33 * d if s < 0 and not wall else 0
        ankle, turn = foot.place(front if s > 0 else rear, 0.44 if s > 0 and bench else 0, pitch)
        pole = foot.direction
        if s > 0:
            pole.x = 0.162 + 0.054 * d if bench else 0.246 - 0.128 * d
        p.leg(s, ankle, pole, turn)
    if wall:
        f = Frame(p, hands=SIDES)
        f.box((0, -0.791, 0.828), (0.861, 0.066, 1.656), "guide")
        for s in SIDES:
            p.hold(s, None, (0, -0.067, 1), -Y, (s, 0.08, -1),
                   wrist=(s * 0.259, -0.727, 1.252), forearm_roll=s * 49)
    else:
        f = hands_on_hips(p)
        if bench:
            f.bench((0, front - 0.057, 0), yaw=90)
            # Rest both hands above the elevated knee.
            knee = p.head("shin1")
            for s in SIDES:
                wrist = knee + Vector((0.09 * s, 0.146, 0.081 - 0.005 * s))
                direction = wrist - p.head(f"arm{s}")
                wrist = p.head(f"arm{s}") + direction.normalized() * min(direction.length, 0.596)
                p.hold(s, None, (-0.157 * s, -1, -0.218), (-s, 0, -0.671),
                       (s, 0.124, 0.1), wrist=wrist, forearm_roll=s * 59)
        else:
            f.rail(0.15, 0.698, 1.148)
            ankle = p.head("foot1")
            contact = ankle.lerp(p.head("shin1"), 0.127)
            f.tube(contact - Z * 0.035, contact + Z * 0.032, 0.057, "band")
            for s in SIDES:
                f.tube(contact + X * (s * 0.043), (0.15 + s * 0.029, 0.698, 0.104), 0.013, "band")
    return f


def side_shift(rig, t):
    d = stroke(t, True)
    p = Pose(rig)
    x = -0.207 * d
    y = 0.034 + d * 0.113
    height = 0.09 + math.sqrt(0.829 ** 2 - (0.589 - 0.085 - x) ** 2 - y ** 2)
    trunk_lean(p, 4 + 21 * d)
    p.hips((x, y, height))
    for s in SIDES:
        p.leg(s, (s * 0.589, 0, 0.09), (s * 0.741, -1, 0), rz(-s * 7))
    return hands_on_hips(p)


def raised_heel(rig, t, *, lateral=False):
    d = stroke(t, True)
    p = Pose(rig)
    if lateral:
        # The inside edge of the trainer contacts the pad as the knee opens.
        turn = ry(-47) @ rz(-9.17)
        ankle = Vector((0.829, -0.043, 0.44 + 0.09 * math.cos(math.radians(47)) + 0.054 * math.sin(math.radians(47))))
        y, height = 0.017 + 0.173 * d, 0.905 - 0.091 * d
        x = ankle.x - 0.085 - math.sqrt(0.83 ** 2 - (height - ankle.z) ** 2 - (y - ankle.y) ** 2)
        trunk_lean(p, 4 + 23 * d)
        pole = (0.82, -1, 0.15)
    else:
        turn = rx(-62) @ rz(-9.17)
        ankle = Vector((0.144, -0.712, 0.44 - sole_at(-62).z))
        x, height = -0.027, 0.897 - 0.051 * d
        y = ankle.y + math.sqrt(0.83 ** 2 - (height - ankle.z) ** 2 - (ankle.x - 0.085 - x) ** 2)
        trunk_lean(p, 4 + 47 * d)
        pole = (0.072, -0.18, 1)
    p.hips((x, y, height))
    p.leg(1, ankle, pole, turn)
    p.leg(-1, (-0.131, 0, 0.09), (-0.136, -1, 0), rz(5))
    f = hands_on_hips(p)
    if lateral:
        f.bench((0.862, 0, 0))
    else:
        f.bench((0, -0.726, 0), yaw=90)
    return f


def rear_foot(rig, t):
    f = split(rig, t, style="empty", move="bench", hold=True)
    for s in SIDES:
        waist(f.pose, s)
    f.open_hands = SIDES
    return f


for name, fn, side, az, el, options in [
    ("standing adductor stretch", side_shift, 1, 21, 10, {}),
    ("standing calf stretch", ankles, -1, 121, 12, {"wall": True}),
    ("banded ankle stretch", ankles, 1, 62, 17, {}),
    ("bench ankle stretch", ankles, 1, 75, 16, {"bench": True}),
    ("bench calf stretch", on_edge, 1, 136, 10, {}),
    ("bench hamstring stretch", raised_heel, 1, 114, 15, {}),
    ("bench adductor stretch", raised_heel, 1, 20, 12, {"lateral": True}),
    ("bench bulgarian split stretch", rear_foot, -1, 51, 14, {}),
]:
    add(name, fn, side=side, loop=False, az=az, el=el, frames=74, **options)
