"""The seated 90/90 family, rotating about two stationary heel contacts."""
import math

from mathutils import Vector
from . import add
from .common import Frame, SIDES, X, Z, rx, rz, stroke
from .mat import plant_shoulder, reach, seat, shoe, sole_height
from .standing_core import long_arm


def legs(p, side):
    for s in SIDES:
        # Swing the knee around its hip-to-heel axis in an arc, staying
        # at a right angle even when passing through the upright centre.
        angle = math.radians((97.5 + s * 5.7 * side) * side)
        pole = Vector((math.sin(angle), 0, math.cos(angle) * 0.704))
        pin = Vector((s * 0.494, -0.436, 0))
        tip = pin + Z * 0.089
        for _ in range(5):
            p.leg(s, tip, pole)
            turn = p.delta[f"shin{s}"] @ rx(12)
            heel = turn @ Vector((0, 0.013, -0.055))
            tip = pin - heel
            tip.z = sole_height(turn)
        p.leg(s, tip, pole, shoe(turn, s))


def switch(rig, t, *, mode):
    moving = mode == "switch"
    back = mode == "back"
    d = stroke(t, not moving)
    side = 1 - 2 * d if moving else 0.819 + 0.181 * d if back else 0.939 + 0.061 * d
    yaw = side * (27 if moving else 9 if back else 47)
    hinge = -7 if moving else -29 - 9 * d if back else 4 + 31 * d
    twist = -yaw * 0.82 if moving or back else 26
    p = seat(rig, lambda p: legs(p, side), yaw=yaw, hinge=hinge, twist=twist,
             offset=0.083 * math.sin(math.radians(yaw)), nod=-hinge * 0.21)
    if moving:
        for s in SIDES:
            long_arm(p, s, (s * 0.079, -1, -0.126), -s * X, (s, 0.31, -0.09))
    elif back:
        for s in SIDES:
            point = Vector((s * 0.29, 0.497 - s * 0.016, 0.028))
            plant_shoulder(p, s, point)
            reach(p, s, point, (s * 0.618, 0.96, -0.041), -Z,
                  elbow=(s * 0.706, 1, 0.36), roll=17)
    else:
        for s in SIDES:
            turn = rz(yaw + twist)
            wrist = Vector((0.311, 0.284, 0.087) if s == 1 else (0.154, -0.381, 0.087))
            plant_shoulder(p, s, wrist, relaxed=True)
            reach(p, s, wrist, turn @ Vector((s * 0.25, -1, -0.432)), -Z,
                  elbow=turn @ Vector((s, 0.56, 0.083)))
    return Frame(p, hands=SIDES)


add("90/90 switch", switch, mode="switch", frames=101, az=24, el=30)
add("90/90 hold", switch, mode="front", loop=False, frames=79, az=155, el=28, side=1)
add("lean-back 90/90 hold", switch, mode="back", loop=False, frames=80, az=125, el=26, side=1)
