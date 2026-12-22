"""Forearm plank: lift the knees from a kneeling plank into a straight line, then hold it."""

import math

from mathutils import Vector

from core_pose import lowest
from equipment import SHOE_PROFILE, SHOE_YAW
from pose import Pose, ease, lerp, rotation, solve

NAME = "plank"
FRAMES = 72
LOOP = False  # a setup that settles into the hold, never jumping back to the start
SETUP = 34  # frames from the kneeling plank to the full plank
ACTIVE = {"abs"}

FOOT = rotation("X", 80)  # shoes tucked on the toes throughout
TOES = 0.66
ELBOW = 0.066  # elbow joint height with the forearm flat on the floor
WRIST = 0.052


def animate(rig):
    rest = Pose(rig)
    upper = rest.length("arm1", "forearm1")
    lower = rest.length("forearm1", "hand1")
    # Anchor the middle of the toe cap horizontally while it rolls between
    # the two front edges of the sole, on either side of vertical.
    foot = rest.rest("foot1")
    sole = [Vector((0, (y - radius) * math.cos(SHOE_YAW), z - foot.z))
            for z, _, y, _, radius in SHOE_PROFILE[1:3]]

    def ankle(turn):
        low, high = (turn @ point for point in sole)
        return Vector((foot.x, TOES - (low.y + high.y) / 2, -min(low.z, high.z)))

    def straight(angle):
        pose = Pose(rig)
        pose.turn(rotation("X", angle))
        pose.place("shin1", foot, ankle(FOOT))
        return pose.head("arm1")

    # Start from the held position, where shoulder to ankle is one line.
    hold = solve(lambda a: straight(a).z - (ELBOW + upper), 60, 90)
    shoulders = straight(hold)
    shin = foot - rest.rest("shin1")

    def posed(angle):
        # Pivot the straight trunk and thighs about the planted elbows.
        # Solve shoe pitch, then rotate the shin to reach that ankle.
        pose = Pose(rig)
        pose.turn(rotation("X", angle))
        pose.place("arm1", rest.rest("arm1"), shoulders)
        knee = pose.head("shin1")
        pitch = solve(lambda a: (ankle(rotation("X", a)) - knee).length - shin.length, 75, 110, steps=20)
        turn = rotation("X", pitch)
        offset = ankle(turn) - knee
        bend = math.atan2(offset.y, -offset.z) - math.atan2(shin.y, -shin.z)
        for side in (-1, 1):
            pose.delta[f"shin{side}"] = rotation("X", math.degrees(bend))
            pose.delta[f"foot{side}"] = turn
        return pose

    # The first frame rests on the knee surface, not the joint centre.
    kneel = solve(lambda a: lowest(posed(a), ("thigh1", "shin1")), hold - 12, hold, steps=16)
    for frame in range(1, FRAMES + 1):
        pose = posed(lerp(kneel, hold, ease((frame - 1) / SETUP)))
        for side in (-1, 1):
            # Elbows under the shoulders, forearms flat and parallel, fists thumb up.
            elbow = Vector((side * shoulders.x, shoulders.y, ELBOW))
            rise, spread = WRIST - ELBOW, side * 0.012
            wrist = elbow + Vector((spread, -(lower ** 2 - rise ** 2 - spread ** 2) ** 0.5, rise))
            pose.hold(side, None, (0, -1, 0), (-side, 0, 0), (side * 0.1, 1, -1), wrist=wrist)
        pose.key(frame)
    return []
