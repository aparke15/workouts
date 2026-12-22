"""Seated dumbbell shoulder press against an upright backrest, elbows a little forward."""

import math

from mathutils import Matrix, Vector

from pose import rep, transform
from presses_pose import mirrored, overhead, press, seated
from presses_props import UPRIGHT, bench_at

NAME = "dumbbell shoulder press"
VARIANT = "upright bench"
FRAMES = 72
ACTIVE = {"front delts", "side delts"}

SCAPULAR = 30  # elbows forward of the shoulders, seen from above
DIP = 45  # upper arm below horizontal with the bells at the shoulders
TOP = 0.215


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.02, bottom=0.48, rise=0.52, end=0.98)
        pose = seated(rig, UPRIGHT)
        pose.elevate(11 * (1 - depth))
        shoulder = pose.head("arm1")
        forward, dip = math.radians(SCAPULAR), math.radians(DIP)
        down = Vector((math.cos(forward) * math.cos(dip), -math.sin(forward) * math.cos(dip), -math.sin(dip)))
        top = Vector((TOP, shoulder.y - 0.02, 0))
        top.z = overhead(pose, top.x, top.y)
        grip, arm = press(pose, down, top, depth)
        placed = []
        for side in (-1, 1):
            point = mirrored(side, grip)
            pose.hold(side, point, (0, 0, 1), (0, -1, 0), mirrored(side, arm))
            placed.append((side, transform(Matrix.Identity(3), point)))
        pose.key(frame)
        if attachments is None:
            attachments = bench_at(UPRIGHT)
            attachments += [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", world))
                            for side, world in placed]
    return attachments
