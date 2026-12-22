"""Knee-supported mobility with the shins resting on the floor."""
import math
from mathutils import Vector
from pose import Pose, ease, lerp, solve
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .tabletop import palm


def kneeling(rig, sit, lean, *, spread=4, yaw=0, head=None):
    p = Pose(rig)
    p.turn(rx(lean))
    if head is not None:
        p.bend("head", rx(head - lean))
    for s in SIDES:
        p.delta[f"thigh{s}"] = rx(-sit) @ ry(-s * spread)
        p.delta[f"shin{s}"] = rz(s * yaw) @ rx(87.8)
        p.delta[f"foot{s}"] = rz(s * yaw) @ rx(146.5) @ rz(-s * 9.17)
    k = p.head("shin1")
    p.root += Vector((0, -k.y, 0.061 - k.z))
    return p


def seated(rig, t, *, backbend=False):
    d = stroke(t, True)
    if backbend:
        p = kneeling(rig, 3 * d, -7 * d)
        p.bend("spine", rx(-33 * d))
        p.bend("head", rx(-13 * d))
        for s in SIDES:
            turn = p.delta["pelvis"]
            wrist = p.point("pelvis", (s * 0.104, 0.141, 1.069))
            p.hold(s, None, turn @ -Z, turn @ -Y, (s * 0.405, 1, -0.3),
                   wrist=wrist, forearm_roll=-s * 19)
        return Frame(p, hands=SIDES)
    p = kneeling(rig, 21 + 43 * d, 5 * (1 - d), spread=2, yaw=-13)
    for s in SIDES:
        sh = p.head(f"arm{s}")
        axis = Vector((-s * 0.144, -0.237 - 0.284 * d, -1)).normalized()
        p.hold(s, None, (-s * 0.081, -0.43 - 0.67 * d, -1 + 0.951 * d),
               (-s * (1 - 0.851 * d), 0, -d), (s * 0.7, 1, 0.135),
               wrist=sh + axis * (0.581 - 0.06 * d), forearm_roll=54 * s)
    f = Frame(p, hands=SIDES)
    f.box((0, 0.359, 0.043), (0.285, 0.221, 0.086), "pad")
    return f


def child(rig, t, *, bench=False):
    d = stroke(t, True)
    # As the hips lower, flex at the hips rather than driving the head
    # through the mat. On a bench the wrists stay above shoulder height.
    sit = lerp(23 if bench else 43, 55, d)
    angle = lerp(54 if bench else 65, 95 if bench else 102.1, d)
    p = kneeling(rig, sit, angle, spread=21, yaw=23, head=angle - 10.1 * d)
    for s in SIDES:
        y = -0.726 if bench else -0.452 - 0.365 * d
        palm(p, s, (0.221 * s, y, 0.472 if bench else 0.032), (0.56 * s, 0.61, 0.715),
             yaw=5 * s, forearm_roll=s * 65)
    f = Frame(p, hands=SIDES)
    if bench:
        f.bench((0, -0.833, 0), yaw=90)
    return f


def puppy(rig, t, *, wrist=False):
    d = stroke(t, True)
    if wrist:
        p = kneeling(rig, 16 * d, 75 - 0.3 * d, head=88)
    else:
        p = kneeling(rig, 0, 75 + 48.64 * d, head=86 + 6 * d)
    for s in SIDES:
        if wrist:
            palm(p, s, (s * 0.246, -0.515, 0.032), (0.14 * s, -1, 0.16),
                 yaw=s * 127, forearm_roll=48 * s)
        else:
            forward = ease((t - (0.112 if s > 0 else 0.167)) / 0.48)
            y = -0.528 - 0.502 * forward
            high = math.sin(math.pi * forward) * 0.068
            palm(p, s, (s * 0.254, y, 0.032 + high), (0.56 * s, 0.274, 0.81),
                 yaw=5 * s, forearm_roll=54 * s)
    return Frame(p, hands=SIDES)


def elbows(rig, t):
    d = stroke(t, True)
    # The elbows have fixed contact on the bench. Intersect upper arm and
    # trunk arcs to recover shoulder height as the hips move backward.
    cap = Vector((0.236, -0.553, 0.486))
    rest = Pose(rig)
    upper = rest.length("arm1", "forearm1")
    shoulder = cap + rx(34 - 51 * d) @ Y * upper
    hip_to_knee = ry(-9) @ (rest.rest("shin1") - rest.rest("thigh1"))

    def hips(sit):
        step = rx(-sit) @ hip_to_knee
        return Vector((cap.x, -step.y, 0.061 - step.z))

    sit = solve(lambda a: (hips(a) - shoulder).length - 0.567, 1, 69, 21)
    lean = math.degrees(math.acos((shoulder.z - hips(sit).z) / 0.567))
    p = kneeling(rig, sit, lean, spread=9, head=lean + 51)
    for s in SIDES:
        joint = Vector((s * cap.x, cap.y, cap.z))
        inward = 0.194
        reach = math.sqrt(p.length("forearm1", "hand1") ** 2 - inward ** 2)
        wrist = joint + Vector((-s * inward, 0, 0)) + rx(-48 * d) @ Z * reach
        sh = p.head(f"arm{s}")
        p.hold(s, None, (0, 0.261 + 0.72 * d, 1 - 0.654 * d), (-s, 0, 0),
               joint - (sh + wrist) / 2, wrist=wrist, forearm_roll=s * 45)
    f = Frame(p, hands=SIDES)
    f.bench((0, -0.702, 0), yaw=90)
    return f


add("hero pose", seated, loop=False, frames=79, az=38, el=14)
add("camel pose", seated, backbend=True, loop=False, frames=84, az=111, el=13)
add("child's pose", child, loop=False, frames=88, az=115, el=18)
add("bench child's pose", child, bench=True, loop=False, frames=84, az=114, el=17)
add("bench lat stretch", elbows, loop=False, frames=80, az=107, el=18)
add("puppy pose", puppy, loop=False, frames=84, az=122, el=17)
add("kneeling wrist stretch", puppy, wrist=True, loop=False, frames=74, az=49, el=16)
