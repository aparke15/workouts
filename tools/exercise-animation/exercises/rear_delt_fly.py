"""Bent-over reverse fly. Sweep in an arc across the back, without rowing."""

from cables import raise_dumbbells
from pose import Pose, lerp, rep, rotation

NAME = "rear delt fly"
VARIANT = "dumbbells"
ACTIVE = {"rear delts", "upper back"}
FRAMES = 76


def animate(rig):
    for frame in range(1, FRAMES + 2):
        lift = rep((frame - 1) / FRAMES, bottom=0.43, rise=0.53)
        pose = Pose(rig)
        pose.turn(rotation("X", 72))
        pose.hips((0, 0.19, 0.845))
        for side in (-1, 1):
            pose.leg(side, (side * 0.17, 0, 0.09), (side * 0.18, -1, 0))
        weights = raise_dumbbells(pose, lerp(-10, 88, lift), 15)
        pose.key(frame)
    return weights
