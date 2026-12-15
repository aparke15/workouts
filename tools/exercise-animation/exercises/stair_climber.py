"""Alternating whole-foot contacts on descending stairs."""

import math

from pose import ease, rotation
from .conditioning import SIDES, cycle, fixed, opposite, shoe

NAME = "stair climber"
VARIANT = "revolving stairs"
FRAMES = 36
ACTIVE = {"glutes"}
RUN, RISE = 0.34, 0.186
LAND_Y, LAND_Z = -0.15, 0.56
RAIL_X, RAIL_Z = 0.32, 1.44
GRIP_X, GRIP_Y = 0.284, -0.303


def movement(pose, t):
    pose.turn(rotation("X", 5))
    pose.delta["head"] = rotation("X", 1)
    pose.hips((0.036 * math.sin(math.tau * t), 0.052,
               1.206 + 0.019 * math.sin(2 * math.tau * t)))
    for side in SIDES:
        phase = opposite(t, side)
        # Both feet travel with their own treads during weight transfer. Lift
        # clear of the nosing before passing the supporting leg.
        y = LAND_Y + 2 * RUN * phase - 2 * RUN * ease((phase - 0.65) / 0.35)
        z = LAND_Z - 2 * RISE * phase + 2 * RISE * ease((phase - 0.55) / 0.3)
        lift = math.sin(math.pi * max(0, phase - 0.55) / 0.45) ** 2
        pose.leg(side, (side * 0.115, y, z + 0.09 + 0.053 * lift),
                 (side * 0.05, -1, 0), shoe(side, 9 * lift))
        pose.hold(side, (side * GRIP_X, GRIP_Y, RAIL_Z), (0, -1, 0),
                  (0, 0, -1), (side * 0.15, 1, -0.7))
    return [fixed("stepmill")]


def animate(rig):
    return cycle(rig, FRAMES, movement)
