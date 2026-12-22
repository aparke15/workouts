"""Long lunges with square or open hips, side reaches and prayer twists."""
import math
from mathutils import Vector
from pose import Pose, ease, lerp
from squats_pose import Foot
from . import add
from .balances import prayer
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .standing_core import long_arm


def rise_arms(p, d):
    p.elevate(14 * d)
    for s in SIDES:
        axis = rx(-41 - 136 * d) @ ry(-s * (6 - 13 * d)) @ -Z
        long_arm(p, s, axis, -s * X, (s, -0.396, -0.844))


def hook(p, d, chair=False):
    # Guide the low elbow around the knee before settling against its
    # outside. Keeping the hands joined leaves the other elbow free to rise.
    sh = p.head("arm-1")
    wrist = p.head("hand-1")
    inside = p.head("forearm-1") - (sh + wrist) / 2
    seat = ease((d - 0.846) / 0.154)
    target = Vector((0.124 - 0.184 * seat if chair else 0.483 - 0.189 * seat, 0, -1))
    around = ease((d - 0.181) / 0.708)
    pole = inside.normalized().lerp(target, around)
    pole.y -= 0.725 * math.sin(math.pi * around)
    hand = p.delta["hand-1"]
    p.hold(-1, None, hand @ -Z, hand @ -Y, pole, wrist=wrist, forearm_roll=-43)


def lunge(rig, t, *, planted=False, twist=False):
    d = stroke(t, True)
    depth = 1 if twist else d
    p = Pose(rig)
    # The long rear leg constrains how far forward the pelvis may travel.
    ankle, shoe = Foot(rig, -1, 0.141, 36 if planted else -6).place(
        0.564 if planted else 0.789, pitch=0 if planted else 62)
    height = lerp(0.674 if planted else 0.715, 0.548, depth)
    y = ankle.y - math.sqrt(0.829 ** 2 - (height - ankle.z) ** 2 - (ankle.x + 0.085) ** 2)
    p.turn(rx(3 if not twist else 6 + 48 * d))
    p.hips((0, y, height))
    p.leg(1, (0.141, -0.54, 0.09), (0.136, -1, 0), rz(-8))
    p.leg(-1, ankle, (-0.45 if planted else -0.081, -1, -0.22), shoe)
    if twist:
        axis = p.delta["spine"]
        p.bend("spine", axis @ ry(17 * d) @ rz(74 * d) @ axis.transposed())
        prayer(p, height=1.325, distance=0.259, elbows=1.51)
        hook(p, d)
    else:
        rise_arms(p, d)
        p.bend("head", rx(-8 * d))
    return Frame(p, hands=SIDES)


def sideways(rig, t, *, kind):
    d = stroke(t, True)
    angle = kind == "angle"
    triangle = kind == "triangle"
    p = Pose(rig)
    half = 0.489 if triangle else 0.619
    x = -0.109 * d if triangle else 0.151 * (1 if angle else d)
    tilt = 77 * d if triangle else 56 * d if angle else 0
    pelvis = tilt * (0.68 if triangle else 0.383)
    p.turn(ry(pelvis))
    sign = 1 if triangle else -1
    hip = ry(pelvis) @ (sign * X * 0.085)
    dx = half * sign - x - hip.x
    z = 0.09 - hip.z + math.sqrt(0.831 ** 2 - dx ** 2 - 0.029 ** 2)
    if triangle:
        # Equal distances to the two ankles keep both knees long while
        # the pelvis tilts and travels toward the back foot.
        slope = hip.z / (half - hip.x)
        h = math.sqrt((0.831 ** 2 - (half - hip.x) ** 2 - hip.z ** 2 - 0.029 ** 2) / (1 + slope ** 2))
        x, z = slope * h, 0.09 + h
    p.hips((x, 0.029, z))
    p.bend("spine", ry(tilt - pelvis))
    p.leg(1, (half, 0, 0.09), (1, -0.128, 0), rz(80.83))
    p.leg(-1, (-half, 0, 0.09), (0.06, -1, 0), rz(22))
    f = Frame(p, hands=SIDES)
    if angle or triangle:
        # Reach down to a block beside the front foot. It stays beside the
        # foot throughout, even while the hand is still above the hip.
        block = Vector((half + (0.058 if triangle else 0.116), -0.178, 0.151))
        f.box(block - Z * 0.0755, (0.209, 0.161, 0.151), "pad")
        target = block + Vector((-0.061, 0, 0.032))
        sh = p.head("arm1")
        reach = (target - sh).normalized()
        axis = X.lerp(reach, d).normalized()
        wrist = sh + axis * min(0.598, (target - sh).length)
        p.hold(1, None, (1, 0.19 * d, 0), -Z, (0.18, -1, 0.115), wrist=wrist, forearm_roll=48)
        reach = ry((143 if angle else 90) * d)
        long_arm(p, -1, reach @ -X, reach @ -Z, (-0.061, -1, 0.1))
        p.bend("head", ry(-12 * d))
    else:
        p.bend("head", rz(71 * d))
        for s in SIDES:
            long_arm(p, s, (s, 0, -0.261 * (1 - d)), -Z, (0, 1, 0.02))
    return f


def prayer_squat(rig, t, *, twist=False):
    d = stroke(t, True)
    p = Pose(rig)
    if twist:
        p.turn(rx(41 + 13 * d))
        p.hips((0, 0.22, 0.602))
        chest = p.delta["spine"]
        p.bend("spine", chest @ ry(13 * d) @ rz(73 * d) @ chest.transposed())
        width, yaw = 0.096, -8
    else:
        p.turn(rx(4 + 17 * d))
        p.hips((0, 0.025 + 0.18 * d, 0.879 - 0.563 * d))
        width, yaw = 0.303, 25
    for s in SIDES:
        foot = Foot(rig, s, width, yaw)
        pole = foot.direction if twist else Vector((s * 1.045, -0.841, 0.11))
        p.leg(s, foot.place(0)[0], pole, foot.turn)
    prayer(p, height=1.303, distance=0.275, elbows=1.57 if twist else 1.231)
    if twist:
        hook(p, d, chair=True)
    p.bend("head", rx(-6 - 8 * d))
    return Frame(p, hands=SIDES)


add("warrior i", lunge, planted=True, side=1, loop=False, frames=88, az=51, el=12)
add("crescent lunge", lunge, side=1, loop=False, frames=87, az=60, el=13)
add("revolved crescent lunge", lunge, twist=True, loop=False, frames=80, az=77, el=16)
add("warrior ii", sideways, kind="warrior", side=1, loop=False, frames=84, az=19, el=11)
add("triangle pose", sideways, kind="triangle", loop=False, frames=80, az=17, el=14)
add("extended side angle pose", sideways, kind="angle", loop=False, frames=81, az=18, el=13)
add("garland pose", prayer_squat, loop=False, frames=86, az=36, el=12)
add("revolved chair pose", prayer_squat, twist=True, loop=False, frames=77, az=61, el=19)
