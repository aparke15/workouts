"""Glute-focused extension on a 45-degree bench, stopping at neutral."""

from mathutils import Matrix, Vector

from hips_props import INCLINE, PLATFORM, ROLLER
from pose import Pose, rep, rotation, transform

NAME = "glute hyperextension"
VARIANT = "45° bench"
FRAMES = 80
ACTIVE = {"glutes"}


def animate(rig):
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.06, bottom=0.49, rise=0.55, end=0.93)
        pose = Pose(rig)
        # Cross the arms in the trunk frame, one forearm just above the other.
        for side in (-1, 1):
            grip = Vector((-side * 0.122, -0.18, 1.449 + side * 0.058))
            pose.hold(side, grip, (-side, 0.18, 0.55), (0, 1, 0), (side * 0.4, -0.55, -1))
        pose.bend("head", rotation("X", 13))
        pose.bend("spine", rotation("X", 6 + 3 * depth))
        # The femurs stay on the pad. Only the pelvis and trunk tip over its lip.
        hinge = rotation("X", 100 * depth)
        pose.delta["pelvis"] = hinge
        pose.bend("spine", hinge)
        pose.hips((0, 0, pose.rest("thigh1").z))
        pose.turn(INCLINE, Vector((0, 0, 0)))
        pose.root += PLATFORM
        pose.key(frame)
    return [("extension-bench", None, Matrix.Identity(4)),
            ("foam-roller", None, transform(INCLINE, PLATFORM + INCLINE @ ROLLER))]
