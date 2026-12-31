"""Level running, belt-matched support followed by toe-off and knee recovery."""

import math

from .conditioning import SIDES, cycle, fixed, opposite, pump, step, stride, stride_curve

NAME = "treadmill"
VARIANT = "running"
FRAMES = 16
ACTIVE = {"calves"}
DECK = 0.14
TRAVEL = 1.44  # metres of belt per stride

# Midfoot lands beneath the body. Ride back with the belt for five frames,
# curl the heel up, bring the knee through and sweep back into contact.
SWING = [(0, -0.115), (5, 0.335), (6, 0.38), (8, 0.313), (10, 0.082),
         (12, -0.158), (14, -0.224), (15, -0.19)]
HEIGHT = [(0, 0), (5, 0), (6, 0.055), (8, 0.185), (10, 0.216),
          (12, 0.13), (14, 0.086), (15, 0.053)]
PITCH = [(0, 1), (2, 0), (3, 2), (5, 30), (7, 57), (9, 41), (12, 7), (14, 0)]


def movement(pose, t):
    stride(pose, t, 6, DECK + 0.91 - 0.03 * math.cos(2 * math.tau * (t - 1.5 / FRAMES)))
    for side in SIDES:
        phase = opposite(t, side)

        planted = phase <= 5 / FRAMES
        y = -0.115 + TRAVEL * phase if planted else stride_curve(SWING, FRAMES, phase)
        lift = 0 if planted else stride_curve(HEIGHT, FRAMES, phase)
        step(pose, side, 0.097, y, DECK + lift, max(0, stride_curve(PITCH, FRAMES, phase)))
        pump(pose, side, -10 + 32 * math.cos(math.tau * (phase - 4 / FRAMES)))
    return [fixed("running-deck")]


def animate(rig):
    return cycle(rig, FRAMES, movement)
