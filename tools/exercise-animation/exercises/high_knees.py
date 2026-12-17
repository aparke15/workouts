"""Alternate forefoot plants with a high thigh and an opposing arm drive."""

import math

from .conditioning import SIDES, cycle, opposite, pump, step, stride, stride_curve

NAME = "high knees"
FRAMES = 18
ACTIVE = set()

# Sample numbers on the working side. Touch down at 0, lift off at 6,
# thigh level at 12 (the opposite foot's midstance), pass under the hip.
FORWARD = [(0, 0), (6, 0), (7, 0.045), (9, -0.065), (12, -0.305), (14, -0.26), (17, -0.038)]
LIFT = [(0, 0), (6, 0), (7, 0.058), (9, 0.223), (12, 0.365), (14, 0.296), (17, 0.054)]
PITCH = [(0, 12), (3, 5), (6, 18), (8, 30), (12, 4), (15, 2)]


def movement(pose, t):
    stride(pose, t, 1, 0.934 - 0.043 * math.cos(2 * math.tau * (t - 3 / FRAMES)))
    for side in SIDES:
        phase = opposite(t, side)
        planted = phase <= 6 / FRAMES
        step(pose, side, 0.103, 0 if planted else stride_curve(FORWARD, FRAMES, phase),
             0 if planted else stride_curve(LIFT, FRAMES, phase), stride_curve(PITCH, FRAMES, phase))
        pump(pose, side, -8 + 43 * math.cos(math.tau * (phase - 3 / FRAMES)))
    return []


def animate(rig):
    return cycle(rig, FRAMES, movement)
