"""Kneeling trunk curl. Knees, hips and toe contacts do not translate."""

import math

from mathutils import Vector

from cables import rope, station
from pose import Pose, rep, rotation, toe

NAME = "cable crunch"
ACTIVE = {"abs"}
FRAMES = 80
KNEE = 0.0616
FOOT = rotation("X", 78)


def kneel(rig):
    pose = Pose(rig)
    # Solve up from the toe and knee contacts with a vertical femur.
    ankle_z = (FOOT @ (pose.rest("foot1") - toe(1))).z
    reach = math.sqrt(pose.length("shin1", "foot1") ** 2 - (ankle_z - KNEE) ** 2)
    pose.turn(rotation("X", 8))
    pose.hips((0, 0, KNEE + pose.length("thigh1", "shin1")))
    for side in (-1, 1):
        pose.leg(side, (side * 0.085, reach, ankle_z), (0, -1, -1), FOOT)
    return pose


def animate(rig):
    equipment = station(-0.99, 1.99)
    for frame in range(1, FRAMES + 2):
        curl = rep((frame - 1) / FRAMES, bottom=0.43, rise=0.55)
        pose = kneel(rig)
        pose.bend("spine", rotation("X", 6 + 45 * curl))
        pose.bend("head", rotation("X", 5 + 11 * curl))
        head = pose.delta["head"]
        for side in (-1, 1):
            # Hold beside the forehead with the wrists in front of the fists,
            # leaving room at the elbows while the rib cage curls.
            grip = pose.point("head", (side * 0.16, -0.17, 1.75))
            handle = rope(pose, side, grip, head @ Vector((-side * 0.2, 0.93, 0.36)),
                          head @ Vector((0, -1, 0.6)),
                          pose.delta["spine"] @ Vector((side * 0.2, -1, -0.7)), thumb_at_stop=False)
            if frame == 1:
                equipment.append(handle)
        pose.key(frame)
    return equipment
