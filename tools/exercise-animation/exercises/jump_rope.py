"""One small two-foot bounce per forward turn of the rope."""

import math

from mathutils import Vector

from pose import rotation
from .conditioning import SIDES, cycle, fixed, step

NAME = "jump rope"
VARIANT = "two-foot bounce"
FRAMES = 14
ACTIVE = {"calves"}

# The cord and both short handles rotate as a unit, in the hands' orbit.
AXIS_Y, AXIS_Z = -0.113, 0.982
WRIST_RADIUS = 0.024
CORD_RADIUS = AXIS_Z - 0.016


def movement(pose, t):
    theta = math.tau * t
    spring = (1 + math.cos(theta)) / 2
    flight = max(0, 1 - (min(t, 1 - t) * FRAMES / 2) ** 2)
    pose.hips((0, 0.014 * (1 - spring), 0.895 + 0.07 * spring + 0.022 * flight))
    for side in SIDES:
        step(pose, side, 0.088, 0, 0.047 * flight, 3 + 10 * spring)
        grip = (side * 0.333, AXIS_Y + WRIST_RADIUS * math.sin(theta),
                AXIS_Z - WRIST_RADIUS * math.cos(theta))
        direction = rotation("X", -45 + 9 * math.sin(theta)) @ Vector((0, 0, -1))
        pose.hold(side, grip, direction, (0, -1, 0), (side * 0.07, 1, 0))
    return [fixed("skipping-rope")]


def animate(rig):
    return cycle(rig, FRAMES, movement)
