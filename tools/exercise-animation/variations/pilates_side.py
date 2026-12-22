"""Side-supported Pilates with the planted hand and knee kept still."""
from mathutils import Vector
from exercises.side_plank import lying
from pose import Pose, lerp, solve
from squats_pose import curve
from . import add
from .common import Frame, SIDES, X, arm, rx, ry, rz, stroke
from .kneeling import kneeling
from .tabletop import palm


def sweep(rig, t):
    p = kneeling(rig, 0, 0)
    p.bend("spine", ry(-59))
    p.bend("head", ry(8))
    palm(p, -1, (-0.545, -0.013, 0.032), (-0.252, 1, -0.075), yaw=-19, forearm_roll=-58)
    # Hold the fingers behind the ear while the top hip swings independently.
    hand = p.point("head", (0.172, -0.027, 1.642))
    p.hold(1, None, p.delta["head"] @ Vector((-0.38, 0.723, 0.592)), p.delta["head"] @ -X,
           p.delta["spine"] @ X, wrist=hand, forearm_roll=36)
    angle = curve([(0.025, 0), (0.311, -54), (0.371, -54), (0.761, 25), (0.81, 25), (0.976, 0)], t)
    point = curve([(0, 15), (0.312, 0), (0.741, 39), (1, 15)], t)
    p.delta["thigh1"] = rz(angle) @ ry(-88)
    p.delta["shin1"] = rz(angle) @ ry(-88) @ rx(5)
    p.delta["foot1"] = rz(angle) @ ry(-88) @ rx(point) @ rz(-9.17)
    return Frame(p, hands=SIDES)


def arch(rig, t):
    d = stroke(t)
    p = Pose(rig)
    post = Vector((0, -0.701, 0.032))
    middle = Vector((0, lerp(0.179, 0.024, d), lerp(0.171, 0.476, d)))
    offset = p.rest("arm-1") - (p.rest("thigh1") + p.rest("thigh-1")) / 2
    # The supporting shoulder remains one arm's length from the wrist.
    tilt = solve(lambda a: (middle + lying(a) @ offset - post).length - 0.598, -4, 78, 24)
    p.turn(lying(tilt))
    p.hips(middle)
    p.bend("head", rx(-10))
    for s in SIDES:
        ankle = Vector((0.166 if s > 0 else -0.057, 0.724, 0.059))
        p.leg(s, ankle, (1, 0.02, 0.425), lying(0) @ rx(17) @ rz(-s * 9.17))
    palm(p, -1, post, (0.812, 0.45, 0.1), yaw=79, forearm_roll=-44)
    turn = rx(74 + 155 * d)
    arm(p, 1, turn @ rz(-48), turn @ rx(4))
    return Frame(p, hands=SIDES)


add("pilates kneeling side kick", sweep, side=1, frames=96, az=29, el=16)
add("pilates side bend", arch, side=-1, frames=91, az=62, el=12)
