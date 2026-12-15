"""Upright exercise bike, level feet over opposing crank pins."""

import math

from pose import IDENTITY, rotation, transform
from .conditioning import SIDES, cycle, fixed, opposite, shoe

NAME = "stationary bike"
VARIANT = "seated"
FRAMES = 24
ACTIVE = set()
AXLE_Y, AXLE_Z, RADIUS = -0.18, 0.325, 0.165
GRIP_Y, GRIP_Z = -0.721, 1.29


def movement(pose, t):
    pose.bend("spine", rotation("X", 27))
    pose.delta["head"] = rotation("X", 9)
    pose.hips((0, 0.09, 1.069))
    props = [fixed("cycle-frame")]
    for side in SIDES:
        angle = math.tau * opposite(t, side)
        y, z = AXLE_Y - RADIUS * math.sin(angle), AXLE_Z + RADIUS * math.cos(angle)
        x = side * 0.129
        pose.leg(side, (x, y + 0.115, z + 0.106), (side * 0.035, -1, 0), shoe(side))
        pose.hold(side, (side * 0.247, GRIP_Y, GRIP_Z), (0, -1, -0.35),
                  (0, 0, -1), (side * 0.24, 0.5, -1))
        props.append(("cycle-pedal", f"foot{side}", transform(IDENTITY, (x, y, z))))
    return props


def animate(rig):
    return cycle(rig, FRAMES, movement)
