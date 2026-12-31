"""Level foot platforms and opposing rocker arms on a cross trainer."""

import math

from pose import IDENTITY, rotation, transform
from .conditioning import SIDES, cycle, fixed, opposite, shoe

NAME = "elliptical"
VARIANT = "moving handles"
FRAMES = 30
ACTIVE = {"glutes"}
PIVOT_Y, PIVOT_Z = -0.44, 0.934
LOWER, UPPER = 0.685, 0.546
HEIGHT, STRIDE, RISE = 0.228, 0.235, 0.084


def rocker(t):
    return math.asin(STRIDE * math.sin(math.tau * t) / LOWER)


def movement(pose, t):
    pose.hips((0.014 * math.cos(math.tau * t), 0.02, 1.047 - 0.007 * math.cos(2 * math.tau * t)))
    props = [fixed("cross-trainer")]
    for side in SIDES:
        phase = opposite(t, side)
        angle = rocker(phase)
        x = side * 0.135
        y = STRIDE * math.sin(math.tau * phase)
        z = HEIGHT - RISE * math.cos(math.tau * phase)
        pose.leg(side, (x, y, z + 0.09), (side * 0.06, -1, 0), shoe(side))
        props.append(("glide-plate", f"foot{side}", transform(IDENTITY, (x, y, z))))
        grip = (side * 0.283, PIVOT_Y - UPPER * math.sin(angle), PIVOT_Z + UPPER * math.cos(angle))
        # Follow the rocker with the shoulder and keep the grip perpendicular
        # to the moving handle instead of folding the wrist on the return.
        blade = 6 - 12 * math.sin(math.tau * phase)
        pose.bend(f"scapula{side}", rotation("Z", side * blade))
        direction = (0, -math.cos(angle), -math.sin(angle))
        pose.hold(side, grip, direction, (-side, 0, 0), (side * 0.28, 1, -0.9))
    return props


def animate(rig):
    return cycle(rig, FRAMES, movement)
