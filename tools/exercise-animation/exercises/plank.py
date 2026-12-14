"""Forearm plank: lift the knees from a kneeling plank into a straight line, then hold it."""

import math

from mathutils import Vector

from pose import Pose, ease, rotation, solve, toe

NAME = "plank"
FRAMES = 72
LOOP = False  # a setup that settles into the hold, never jumping back to the start
SETUP = 34  # frames from the kneeling plank to the full plank
ACTIVE = {"abs"}

FOOT = rotation("X", 80)  # shoes tucked on the toes throughout
TOES = 0.66
ELBOW = 0.066  # elbow joint height with the forearm flat on the floor
WRIST = 0.052
KNEE = 0.07  # knee joint height resting on the floor


def animate(rig):
    rest = Pose(rig)
    upper = rest.length("arm1", "forearm1")
    lower = rest.length("forearm1", "hand1")
    ankle = Vector((toe(1).x, TOES, 0)) - FOOT @ (toe(1) - rest.rest("foot1"))

    def straight(incline):
        # The rigid body pivots about the ankles: where do the shoulders land?
        pose = Pose(rig)
        pose.turn(rotation("X", 90 - incline))
        pose.place("shin1", pose.rest("foot1"), ankle)
        return pose.head("arm1").z - (ELBOW + upper)

    incline = solve(straight, 0, 30)
    final = Pose(rig)
    final.turn(rotation("X", 90 - incline))
    final.place("shin1", final.rest("foot1"), ankle)
    shoulders = final.head("arm1")

    def ankle_for(foot):
        return Vector((toe(1).x, TOES, 0)) - foot @ (toe(1) - rest.rest("foot1"))

    def kneeling_knee(angle):
        # Toes stay tucked on the same spot while the knee rests on the floor.
        foot = rotation("X", angle)
        ankle = ankle_for(foot)
        rise = KNEE - ankle.z
        return Vector((rest.rest("shin1").x, ankle.y - (shin ** 2 - rise ** 2) ** 0.5, KNEE)), foot

    def kneeling(angle):
        knee, _ = kneeling_knee(angle)
        return (knee - shoulders).length - reach

    shin = rest.length("shin1", "foot1")
    # A kneeling plank keeps the shoulder, hip and knee in one line.
    reach = (rest.rest("shin1") - rest.rest("arm1")).length
    knee, kneel_foot = kneeling_knee(solve(kneeling, 30, 100))
    plank_knee = final.head("shin1")
    drop = math.degrees(math.atan2(-(knee - shoulders).z, (knee - shoulders).y)
                        - math.atan2(-(plank_knee - shoulders).z, (plank_knee - shoulders).y))

    def posed(t):
        # Same shoulders throughout; the trunk and knees rise about them.
        foot = kneel_foot.to_quaternion().slerp(FOOT.to_quaternion(), t).to_matrix()
        pose = Pose(rig)
        pose.turn(rotation("X", 90 - incline + drop * (1 - t)))
        pose.place("arm1", pose.rest("arm1"), shoulders)
        target = ankle_for(foot)
        for side in (-1, 1):
            pose.leg(side, Vector((side * target.x, target.y, target.z)), (0, 0.1, -1), foot)
        return pose

    for frame in range(1, FRAMES + 2):
        pose = posed(ease((frame - 1) / SETUP))
        for side in (-1, 1):
            # Elbows under the shoulders, forearms flat and parallel, fists thumb up.
            elbow = Vector((side * shoulders.x, shoulders.y, ELBOW))
            rise, spread = WRIST - ELBOW, side * 0.012
            wrist = elbow + Vector((spread, -(lower ** 2 - rise ** 2 - spread ** 2) ** 0.5, rise))
            pose.hold(side, None, (0, -1, 0), (-side, 0, 0), (side * 0.1, 1, -1), wrist=wrist)
        pose.key(frame)
    return []
