"""One uninterrupted Turkish get-up. Reverse the same contacts to return."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep, solve
from squats_pose import Foot, curve

from . import add
from .ballistics import turn_bell
from .common import Frame, X, Y, Z, rx, ry, rz
from .inversions import sole_at
from .lunges import plant
from .tabletop import palm


def support(rig, k):
    p = Pose(rig)
    roll = ease((k - 2) / 12)
    pitch = curve([(2, -90), (14, -54), (26, -20), (35, -32), (48, -7),
                   (60, 0), (67, 9), (81, 0)], k)
    pelvis = curve([(2, -96), (14, -69), (26, -39), (35, -27), (48, 0),
                    (60, 0), (67, 9), (81, 0)], k)
    p.turn(rx(pelvis))
    # Initial elbow and heel of the hand both meet the mat. Solve the
    # shoulder on its arc around the elbow before pushing off that elbow.
    rest = Vector((-0.236, 0.567, 0.131))
    elbow = rest + (Vector((-0.461, 0.352, 0.085)) - rest).normalized() * p.length("arm1", "forearm1")
    post = elbow + Vector((-0.615, -0.789, -0.188)).normalized() * p.length("forearm1", "hand1")
    target = rest.lerp(Vector((-0.35, 0.441, 0.357)), roll)
    target = elbow + (target - elbow).normalized() * p.length("arm1", "forearm1")
    z = curve([(2, 0.1422), (14, 0.145), (26, 0.146), (35, 0.364),
               (42, 0.491), (48, 0.474), (62, 0.474), (73, 0.781), (83, 0.91)], k)
    x = curve([(26, 0), (36, -0.015), (48, 0), (61, 0), (72, 0.096), (83, 0.039)], k)
    y = curve([(26, 0), (36, -0.084), (48, 0), (61, 0), (74, -0.343),
               (83, -0.398)], k)
    p.hips((x, y, z))
    base = p.head("spine")
    offset = rx(pitch) @ (p.rest("arm-1") - p.rest("spine"))

    yaw = 0

    def shoulder(tilt):
        return base + rz(yaw) @ ry(-tilt) @ offset

    if k <= 14:
        lean = solve(lambda a: shoulder(a).z - target.z, -31, 61, 25)
        arm = p.length("arm1", "forearm1")
        yaw = solve(lambda a: (base + rz(a) @ ry(-lean) @ offset - elbow).length - arm, -40, 30, 24)
    elif k <= 48:
        yaw = 5.52 * (1 - ease((k - 14) / 12))
        distance = lerp(0.5437, 0.598, ease((k - 14) / 12))
        lean = solve(lambda a: (shoulder(a) - post).length - distance, -4, 86, 26)
    else:
        lean = 59.14 * (1 - ease((k - 48) / 12))
    chest = rz(yaw) @ ry(-lean) @ rx(pitch)
    p.bend("spine", chest @ rx(-pelvis))
    look = rep(k, 1, 20, 53, 69)
    p.bend("head", chest @ rz(29 * look) @ rx(-23 * look - 6) @ chest.transposed())
    p.delta["scapula1"] = chest @ ry(-15 * ease((k - 27) / 32))
    return p, elbow, post


def feet(p, k):
    rise = ease((k - 62) / 21)
    step = ease((k - 70) / 13)
    front = Foot(p.rig, 1, 0.176, -3)
    # Turn the long leg under the pelvis as the hips clear the heel.
    sweep = ease((k - 33) / 15)
    yaw = lerp(-25, 0, sweep)
    pitch = curve([(34, -58), (40, 3), (48, 71), (67, 71), (72, 56), (83, 0)], k)
    x = curve([(33, -0.445), (38, -0.527), (48, -0.139), (67, -0.139), (83, -0.112)], k)
    y = curve([(33, -0.7526), (40, -0.121), (48, 0.392), (67, 0.392)], k)
    y += sole_at(71).y - sole_at(pitch).y if k > 67 else 0
    y = lerp(y, -0.41, step)
    lift = rep(k, 33, 40, 41, 48) * 0.09 + math.sin(step * math.pi) * 0.129
    turn = rz(yaw) @ rx(pitch) @ rz(9.17)
    ankle = Vector((x, y, lift - sole_at(pitch).z))
    knee = Vector((-0.277, -0.34, 1)).lerp(Vector((-0.05, -0.84, -1)), sweep)
    knee.x -= 0.85 * math.sin(sweep * math.pi)
    knee.z += rise * 0.84
    front_knee = (0.217, -1, 0.58 * (1 - rise))
    if k <= 33:
        foot, shoe = front.place(-0.413)
        p.leg(1, foot, front_knee, shoe)
        p.reach("thigh-1", "shin-1", "foot-1", ankle, knee, -Y, limit=0.9996)
        p.delta["foot-1"] = turn
    else:
        plant(p, {1: front.place(-0.413), -1: (ankle, turn)}, {1: front_knee, -1: knee})


def getup(rig, t):
    k = min(t, 1 - t) * 176
    p, elbow, post = support(rig, k)
    feet(p, k)
    shoulder = p.head("arm-1")
    push = ease((k - 14) / 11)
    pole = (elbow - (shoulder + post) / 2).lerp(Vector((-0.072, 0.23, -0.055)), push)
    free = ease((k - 48) / 12)
    if not free:
        palm(p, -1, post, pole, yaw=-36, forearm_roll=-42)
    else:
        axis = (post - shoulder).normalized().lerp(Vector((-0.296, -0.112, -1)), free).normalized()
        direction = Vector((-0.592, -0.805, -0.07)).lerp(axis, free)
        inside = (-Z).lerp(X, free)
        pole = pole.lerp(Vector((-0.12, 1, 0)), free)
        p.hold(-1, None, direction, inside, pole, wrist=shoulder + axis * 0.598, forearm_roll=-42)
    # The pressing arm stays vertical while the torso turns underneath it.
    p.hold(1, None, Z, -X, (0.52, -1, -0.23), wrist=p.head("arm1") + Z * 0.6, forearm_roll=37)
    f = Frame(p, hands=(-1,))
    turn_bell(f, 1, ry(-55) @ rz(78), 1)
    return f


add("kettlebell turkish get ups", getup, side=1, bilateral=["abs", "glutes"], frames=176, az=31, el=18)
