"""Seated lat pulldown: a straight bar on a vertical cable, from overhead to the upper chest."""

import math

from mathutils import Matrix, Vector

from pose import Pose, lerp, rep, rotation, transform

NAME = "lat pulldown"
FRAMES = 72
ACTIVE = {"lats"}

HIPS = Vector((0, 0.03, 0.585))  # fixed hip midpoint on the padded seat
GRIP = 0.355
BAR_Y = -0.006  # vertical cable just in front of the lifted chest
CHEST = 1.105


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES
        depth = rep(phase, start=0.07, bottom=0.42, rise=0.5, end=0.91)
        # Set the shoulders just before bending the elbows. Release them
        # last, into the overhead stretch. Work in the upright torso frame.
        down = rep(phase, start=0.035, bottom=0.36, rise=0.52, end=0.95)
        pose = Pose(rig)
        for side in (-1, 1):
            lower = rotation("Y", side * lerp(-9, 7, down))
            retract = rotation("Z", side * lerp(-5, 6, depth))
            pose.bend(f"scapula{side}", retract @ lower)
        # Tip as a unit at the hips, keeping the neck long and gaze forward.
        pose.turn(rotation("X", -lerp(5, 13.5, depth)))
        pose.bend("head", rotation("X", lerp(1, 5, depth)))
        pose.hips(HIPS)
        for side in (-1, 1):
            # Thighs forward under the rollers, feet flat ahead of the knees.
            pose.leg(side, (side * 0.15, -0.43, 0.09), (side * 0.2, -0.6, 1), rotation("Z", side * 8))
        shoulder = pose.head("arm1")
        reach = (pose.length("arm1", "forearm1") + pose.length("forearm1", "hand1")) * 0.995
        top = shoulder.z + math.sqrt(reach ** 2 - (GRIP - shoulder.x) ** 2 - (shoulder.y - BAR_Y) ** 2) + 0.085
        bar = Vector((0, BAR_Y, lerp(top, CHEST, depth)))
        for side in (-1, 1):
            pose.hold(side, bar + Vector((side * GRIP, 0, 0)), (0, 0, 1), (0, -1, 0),
                      (side * lerp(1, 0.32, depth), 0.15, -1))
        pose.key(frame)
        if attachments is None:
            attachments = [("pulldown-seat", None, Matrix.Identity(4)),
                           ("lat-bar", "hand1", pose.placement("hand1", transform(Matrix.Identity(3), bar)))]
    return attachments
