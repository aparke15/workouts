"""Glute-focused extension on a 45-degree bench, stopping at neutral."""

from mathutils import Matrix, Vector

from hips_props import INCLINE, PLATFORM, ROLLER
from pose import Pose, rep, rotation, transform

NAME = "glute hyperextension"
VARIANT = "45° bench"
FRAMES = 80
ACTIVE = {"glutes"}


def extension(rig, depth):
    pose = Pose(rig)
    # The lower arm wraps in front of the upper one. Stagger the elbows
    # in depth as well as the fists so the forearms clear each other.
    for side in (-1, 1):
        grip = Vector((-side * 0.12, -0.22 + side * 0.05, 1.44 + side * 0.055))
        elbow = (side * 0.4, -0.55 + side * 0.3, -1)
        pose.hold(side, grip, (-side, 0.18, 0.55), (0, 1, 0), elbow)
    pose.bend("head", rotation("X", 13))
    pose.bend("spine", rotation("X", 6 + 3 * depth))
    # The femurs stay on the pad. Only the pelvis and trunk tip over its lip.
    hinge = rotation("X", 100 * depth)
    pose.delta["pelvis"] = hinge
    pose.bend("spine", hinge)
    pose.hips((0, 0, pose.rest("thigh1").z))
    pose.turn(INCLINE, Vector((0, 0, 0)))
    pose.root += PLATFORM
    return pose, [("extension-bench", None, Matrix.Identity(4)),
                  ("foam-roller", None, transform(INCLINE, PLATFORM + INCLINE @ ROLLER))]


def animate(rig):
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.06, bottom=0.49, rise=0.55, end=0.93)
        pose, parts = extension(rig, depth)
        pose.key(frame)
    return parts
