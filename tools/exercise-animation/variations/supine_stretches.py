"""Hip flexion, a supported spinal twist and a forearm-supported back bend."""
import math

from mathutils import Vector
from pose import ease, rep
from . import add
from .common import Frame, SIDES, X, Z, rx, ry, rz, stroke
from .leg_core import back, sides
from .mat import reach, shoe
from .seated_folds import extend
from .tabletop import palm


def draw_knee(p, d):
    if d < 1:
        extend(p, 1, width=0.147)
    for key, target in (("thigh1", rx(-215)), ("shin1", rx(-78)), ("foot1", shoe(rx(-71), 1))):
        a = p.delta[key].to_quaternion()
        p.delta[key] = a.slerp(target.to_quaternion(), d).to_matrix()


def hug(rig, t):
    d = ease((t - 0.053) / 0.536)
    wrap = ease((t - 0.167) / 0.464)
    p = back(rig)
    extend(p, -1, width=0.152)
    draw_knee(p, d)
    knee = p.head("shin1")
    for s in SIDES:
        start = Vector((0.306 * s, 0.021, 0.078))
        end = knee + Vector((s * 0.118, -0.105 - s * 0.056, 0.099 - s * 0.01))
        wrist = start.lerp(end, wrap)
        wrist.x += s * 0.124 * math.sin(math.pi * wrap)
        wrist.z += 0.273 * math.sin(math.pi * wrap)
        axis = rz(-s * 52 * wrap)
        inward = (-s * X).lerp(-Z, wrap)
        reach(p, s, wrist, axis @ Vector((0, -1, -0.239 * wrap)), inward,
              elbow=(s, -0.226, -0.427), roll=38)
    return Frame(p, hands=SIDES)


def baby(rig, t):
    draw = stroke(t, True)
    grip = ease((t - 0.029) / 0.344)
    p = back(rig, tilt=14 + 5 * draw)
    for s in SIDES:
        origin = p.head(f"thigh{s}")
        # Stack the ankles over the knees, then lower both knees outside
        # the rib cage while maintaining vertical shins.
        direction = Vector((s * (0.273 - 0.021 * draw), 0.157 + 0.142 * draw, 0.271 - 0.17 * draw))
        knee = origin + direction.normalized() * p.length("thigh1", "shin1")
        ankle = knee + Z * p.length("shin1", "foot1")
        pole = knee - (origin + ankle) / 2
        p.leg(s, ankle, pole, shoe(rx(-180), s))
        sh = p.head(f"arm{s}")
        start = sh + Vector((s * 0.191, -0.443, 0.188))
        target = ankle + Vector((s * 0.094, 0.067, -0.092))
        wrist = start.lerp(target, grip)
        reach(p, s, wrist, (-s * 0.19, -0.57 + 0.644 * grip, 1), -s * X,
              elbow=(s, 0.334, -0.253), roll=46)
    return Frame(p, hands=SIDES)


def twist(rig, t):
    bend = ease((t - 0.035) / 0.267)
    roll = ease((t - 0.295) / 0.396)
    p = back(rig, tilt=6 + 36 * roll, roll=-48 * roll)
    extend(p, -1, distance=0.827 - 0.032 * roll, width=0.132)
    draw_knee(p, bend)
    p.bend("thigh1", ry(-126.5 * roll))
    if roll:
        p.delta["shin1"] = rx(3.49 * roll) @ ry(-94 * roll) @ rx(-78 - 20 * roll)
        p.delta["foot1"] = shoe(ry(-90 * roll) @ rx(-71 - 17 * roll), 1)
    p.bend("head", ry(47 * roll))
    sides(p, wide=True)
    return Frame(p, hands=SIDES)


def fish(rig, t):
    lift = rep(t, 0.044, 0.358, 0.657, 0.958)
    head = rep(t, 0.126, 0.43, 0.583, 0.862)
    p = back(rig)
    p.bend("spine", rx(13 * lift))
    # Lead with the chest on the way up. Lift the head clear before
    # lowering the ribs, so the return does not pivot on the crown.
    p.delta["head"] = rx(-98 - 37.3 * head)
    for s in SIDES:
        extend(p, s)
        sh = p.head(f"arm{s}")
        elbow = Vector((s * 0.221, sh.y, 0.069))
        elbow.y -= math.sqrt(p.length("arm1", "forearm1") ** 2 - (elbow - sh).length_squared)
        wrist = Vector((s * 0.123, elbow.y, 0.032))
        wrist.y -= math.sqrt(p.length("forearm1", "hand1") ** 2 - (wrist - elbow).length_squared)
        palm(p, s, wrist, elbow - (wrist + sh) / 2, yaw=-s * 6, forearm_roll=s * 47)
    return Frame(p, hands=SIDES)


add("knee-to-chest stretch", hug, side=1, loop=False, frames=89, az=126, el=21)
add("happy baby pose", baby, loop=False, frames=85, az=33, el=26)
add("supine spinal twist", twist, side=1, loop=False, frames=104, az=63, el=36)
add("fish pose", fish, frames=103, until=0.58, dwell=12, az=71, el=13)
