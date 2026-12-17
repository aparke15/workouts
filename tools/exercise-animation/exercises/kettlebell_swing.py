"""Two-hand kettlebell swing: hinge, hike, hip snap and float to chest height."""

import math

from mathutils import Vector

from pose import Pose, align, periodic, rotation, transform

NAME = "kettlebell swing"
FRAMES = 40  # one 2 s rep, timed by the hips
ACTIVE = {"glutes", "hamstrings"}

STANCE = 0.23
TOE_OUT = 8
HANDS = 0.048  # each fist's centre on the handle
# Phase keys: trunk hinge, hips back, hips down (m) and arm angle forward of vertical.
HINGE = [(0, 0), (0.18, 2), (0.3, 16), (0.48, 66), (0.6, 50), (0.74, 6), (0.87, -3)]
BACK = [(0, 0), (0.18, 0), (0.3, 0.04), (0.48, 0.19), (0.6, 0.15), (0.74, 0.02), (0.87, -0.01)]
DROP = [(0, 0.02), (0.18, 0.02), (0.3, 0.035), (0.48, 0.1), (0.6, 0.09), (0.74, 0.025), (0.87, 0.02)]
ARMS = [(0, 86), (0.18, 42), (0.3, 0), (0.48, -50), (0.6, -32), (0.74, 30), (0.87, 72)]


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES
        pose = Pose(rig)
        pose.turn(rotation("X", periodic(HINGE, phase)))
        pose.hips((0, periodic(BACK, phase), 0.905 - periodic(DROP, phase)))
        for side in (-1, 1):
            pose.leg(side, (side * STANCE, 0.02, 0.09), (side * 0.45, -1, 0), rotation("Z", side * TOE_OUT))
        swing = rotation("X", -periodic(ARMS, phase))
        middle = (pose.head("arm1") + pose.head("arm-1")) / 2
        span = pose.head("arm1").x - HANDS
        length = (pose.length("arm1", "forearm1") + pose.length("forearm1", "hand1")) * 0.97 + 0.085
        handle = middle + swing @ Vector((0, 0, -math.sqrt(length ** 2 - span ** 2)))
        for side in (-1, 1):
            grip = handle + Vector((side * HANDS, 0, 0))
            pose.hold(side, grip, grip - pose.head(f"arm{side}"), swing @ Vector((0, 1, 0)),
                      swing @ Vector((side * 0.3, 1, 0)))
        bell = transform(align((0, 0, -1), (1, 0, 0), swing @ Vector((0, 0, -1)), (1, 0, 0)), handle)
        pose.key(frame)
        if attachments is None:
            attachments = [("kettlebell", "hand1", pose.placement("hand1", bell))]
    return attachments
