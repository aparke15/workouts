"""Supported rotation, frog and pigeon on a fixed mat plane."""
import math
from mathutils import Vector
from pose import Pose, align, ease, rep
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .kneeling import kneeling
from .tabletop import palm


def thread(rig, t, *, flow=False):
    under = rep(t, 0.434, 0.719, 0.782, 0.98) if flow else stroke(t, True)
    up = rep(t, 0.012, 0.202, 0.247, 0.424) if flow else 0
    tilt = 75 + 34 * under + 10 * up
    p = kneeling(rig, 0, tilt)
    chest = rx(tilt) @ rz(67 * up - 68 * under)
    p.bend("spine", chest @ rx(-tilt))
    p.bend("head", chest @ rz(11 * (up - under)) @ rx(-9 * under) @ chest.transposed())
    p.bend("head", rx(40.9 * under))
    palm(p, -1, (-0.248, -0.561, 0.032), (-0.343, 1, 0.119), yaw=-5, forearm_roll=-52)
    if up:
        sh = p.head("arm1")
        arm = ry(-176 * up)
        takeoff = ease(up / 0.407)
        wrist = Vector((0.248, -0.561, 0.032)).lerp(sh + arm @ (-0.597 * Z), takeoff)
        hand = arm @ rx(-86 * (1 - takeoff))
        wrist.z = max(wrist.z, 0.032 + 0.183 * max(0, (hand @ Z).z))
        p.hold(1, None, hand @ -Z, hand @ Y, (0.343, 1, 0.119), wrist=wrist, forearm_roll=52)
    else:
        # Turn the palm over on the way under the supporting arm. The
        # tucked hand passes behind that wrist, never through it.
        start = p.hand_rotation(1, rx(4) @ -Y, rx(4) @ -Z).to_quaternion()
        end = p.hand_rotation(1, -X, Z).to_quaternion()
        turn = start.slerp(end, ease(under / 0.74)).to_matrix()
        lift = math.sin(math.pi * under)
        wrist = Vector((0.248 - 0.733 * under, -0.561 + 0.251 * under, 0.032 + 0.023 * under + lift * 0.107))
        wrist.z = max(wrist.z, 0.032 + 0.183 * max(0, (turn @ Z).z))
        p.hold(1, None, turn @ -Z, turn @ -Y, (0.343, 1, 0.119), wrist=wrist, forearm_roll=52)
    return Frame(p, hands=SIDES)


def frog(rig, t):
    d = stroke(t, True)
    p = kneeling(rig, 22 * d, 75 - 4.8 * d, spread=9 + 54 * d, head=88)
    for s in SIDES:
        # Ankles behind the knees, medial side of each shoe on the mat.
        p.delta[f"shin{s}"] = rx(86.58)
        p.delta[f"foot{s}"] = align(-Y, -Z, s * X, Y) @ rz(-s * 9.17)
        wrist = Vector((s * 0.246, -0.536 - 0.226 * d, 0.032))
        palm(p, s, wrist, (s * 0.127, 1, -0.512 * d), yaw=-s * 3, forearm_roll=s * 51)
    return Frame(p, hands=SIDES)


def pigeon(rig, t):
    d = stroke(t, True)
    p = Pose(rig)
    p.turn(rx(66 - 21 * d))
    p.bend("head", rx(-23))
    p.hips((0, 0.039, 0.376 - 0.209 * d))
    hip = p.head("thigh-1")
    length = math.sqrt(0.832 ** 2 - (hip.z - 0.068) ** 2 - 0.054 ** 2)
    p.leg(-1, (-0.139, hip.y + length, 0.068), (-0.05, 0, -1), rx(146.5) @ rz(9.17))
    # At a fixed knee height the two segment lengths project to two
    # circles in the mat plane. Use their outer, forward intersection.
    ankle = Vector((-0.099, -0.14, 0.059))
    knee_z = 0.062
    hip = p.head("thigh1")
    span = ankle - hip
    span.z = 0
    first = p.length("thigh1", "shin1") ** 2 - (hip.z - knee_z) ** 2
    second = p.length("shin1", "foot1") ** 2 - (ankle.z - knee_z) ** 2
    along = (first - second + span.length_squared) / (2 * span.length)
    axis = span.normalized()
    knee = hip + axis * along + Z.cross(axis) * math.sqrt(first - along ** 2)
    knee.z = knee_z
    p.leg(1, ankle, knee - (ankle + hip) / 2, ry(90) @ rz(-9.17))
    for s in SIDES:
        palm(p, s, (s * 0.397, -0.453, 0.032), (s * 0.621, 1, 0.16),
             yaw=14 * s, forearm_roll=s * 61)
    return Frame(p, hands=SIDES)


add("thread the needle", thread, side=1, loop=False, az=38, el=20, frames=79)
add("thread the needle flow", thread, flow=True, az=47, el=19, frames=126)
add("frog stretch", frog, loop=False, az=149, el=22, frames=83)
add("pigeon stretch", pigeon, side=1, loop=False, az=61, el=18, frames=81)
