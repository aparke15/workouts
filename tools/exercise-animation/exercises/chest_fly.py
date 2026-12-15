"""Flat dumbbell fly: one fixed elbow bend, with the whole arm opening from the shoulder."""

import math

from mathutils import Matrix, Vector

from pose import align, lerp, rep, rotation, solve, transform
from presses_pose import mirrored, supine

NAME = "chest fly"
VARIANT = "dumbbells"
FRAMES = 72
ACTIVE = {"chest"}

BEND = 25  # elbow flexion, the same in every frame
CLOSED = 0.095  # half the distance between the grips at the top, bells just apart
OPEN = 97  # upper arm from vertical at the bottom
# The arms sweep one flat plane, tipped so the bells meet over the chest and
# open beside it rather than beside the shoulders.
UP = rotation("X", 8) @ Vector((0, 0, 1))
OUT = rotation("Z", -12) @ Vector((1, 0, 0))
OUT = (OUT - UP * OUT.dot(UP)).normalized()


def ray(degrees):
    a = math.radians(degrees)
    return UP * math.cos(a) + OUT * math.sin(a)


def grip_axes(along, depth):
    """Handle and palm directions: handles parallel over the chest, square to the sweep when open."""
    handle = Vector((0, 1, 0)).slerp(UP.cross(OUT).normalized(), depth)
    handle = (handle - along * handle.dot(along)).normalized()
    return handle, along.cross(handle)


def arm(pose, angle):
    """Elbow, wrist and forearm direction with the upper arm `angle` degrees out from the top."""
    elbow = pose.head("arm1") + ray(angle) * pose.length("arm1", "forearm1")
    along = ray(angle - BEND)
    return elbow, elbow + along * pose.length("forearm1", "hand1"), along


def animate(rig):
    start = supine(rig)

    def gap(angle):
        _, wrist, along = arm(start, angle)
        hand = start.hand_rotation(1, along, grip_axes(along, 0)[1])
        return (wrist + hand @ (start.grip(1) - start.rest("hand1"))).x - CLOSED

    closed = solve(gap, -30, 60)
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.04, bottom=0.47, rise=0.54, end=0.93)
        pose = supine(rig)
        shoulder = pose.head("arm1")
        elbow, wrist, along = arm(pose, lerp(closed, OPEN, depth))
        handle, palm = grip_axes(along, depth)
        placed = []
        for side in (-1, 1):
            pose.hold(side, None, mirrored(side, along), mirrored(side, palm),
                      mirrored(side, elbow - shoulder), wrist=mirrored(side, wrist))
            bell = align((1, 0, 0), (0, 0, 1), mirrored(side, handle), mirrored(side, along))
            placed.append((side, transform(bell, pose.point(f"hand{side}", pose.grip(side)))))
        pose.key(frame)
        if attachments is None:
            attachments = [("bench", None, Matrix.Identity(4))]
            attachments += [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", world))
                            for side, world in placed]
    return attachments
