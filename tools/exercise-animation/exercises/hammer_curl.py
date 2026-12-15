"""Simultaneous hammer curls. The thumb end leads from thigh to shoulder."""

from pose import Pose, rep, rotation
from pulls import neutral_dumbbell

NAME = "hammer curl"
VARIANT = "dumbbells"
FRAMES = 72
ACTIVE = {"biceps"}


def animate(rig):
    for i in range(FRAMES + 1):
        lift = rep(i / FRAMES, start=0.04, bottom=0.42, rise=0.51, end=0.95)
        pose = Pose(rig)
        bells = []
        for side in (-1, 1):
            # A sagittal arc around a quiet elbow. The shaft rotates with
            # the forearm in this plane, never supinating into a regular curl.
            upper = rotation("X", 2 - 4 * lift) @ rotation("Y", -side * 8)
            lower = rotation("X", -8 - 114 * lift) @ rotation("Y", -side * 4)
            bells.append(neutral_dumbbell(pose, side, upper, lower))
        pose.key(i + 1)
    return bells
