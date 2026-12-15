"""Parallel-bar dip with a slight forward lean, knees bent and the legs quiet."""

import math

from mathutils import Vector

from pose import Pose, lerp, rep, rotation
from presses_pose import LOCKOUT, arm_length, mirrored
from presses_props import DIP_BAR, DIP_HEIGHT, dip_station

NAME = "dip"
FRAMES = 72
ACTIVE = {"chest", "triceps"}

LEAN = (10, 27)  # trunk forward of vertical at the top and bottom
FORWARD = (-0.03, -0.225)  # shoulder joints ahead of the hands
BOTTOM = 0.27  # shoulder joints above the wrists, level with the elbows
THIGH = -6  # held leg angles from vertical
SHIN = 78


def animate(rig):
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.47, rise=0.53, end=0.9)
        pose = Pose(rig)
        pose.turn(rotation("X", lerp(*LEAN, depth)))
        wrist = Vector((DIP_BAR, 0, DIP_HEIGHT + 0.085))
        x = pose.rest("arm1").x
        top = ((arm_length(pose) * LOCKOUT) ** 2 - (wrist.x - x) ** 2 - FORWARD[0] ** 2) ** 0.5
        shoulders = Vector((x, lerp(*FORWARD, depth), wrist.z + lerp(top, BOTTOM, depth)))
        pose.place("arm1", pose.rest("arm1"), shoulders)
        for side in (-1, 1):
            hip = pose.head(f"thigh{side}")
            thigh, shin = math.radians(THIGH), math.radians(SHIN)
            knee = hip + Vector((side * 0.03, math.sin(thigh), -math.cos(thigh))) * pose.length("thigh1", "shin1")
            ankle = knee + Vector((-side * 0.06, math.sin(shin), -math.cos(shin))) * pose.length("shin1", "foot1")
            pose.leg(side, ankle, (side * 0.05, -1, -0.2), rotation("X", SHIN + 25))
            # Elbows track straight back over the hands.
            pose.hold(side, mirrored(side, (DIP_BAR, 0, DIP_HEIGHT)), (0, 0, -1), (-side, 0, 0),
                      (side * 0.15, 1, 0.25))
        pose.key(frame)
    return dip_station()
