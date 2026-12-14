"""Push-up on the knuckles: a rigid plank pivoting on planted toes."""

from mathutils import Vector

from pose import Pose, rep, rotation, solve, toe

NAME = "push-up"
FRAMES = 72
ACTIVE = {"chest"}

FOOT = rotation("X", 78)  # shoes stay tucked on the toes
TOES = 0.62  # world Y of the toe contact
HANDS = 0.31  # half-width of the fists, a little outside the shoulders
FIST = 0.044  # grip centre above the floor with the knuckles down
BOTTOM = 0.215  # shoulder joint height with the chest just off the floor


def plank(rig, incline):
    """The straight body tilted `incline` degrees up from the planted toes."""
    pose = Pose(rig)
    pose.turn(rotation("X", 90 - incline))
    # The toe contact and the tucked shoe fix the ankle. The shins pivot about it.
    ankle = pose.rest("foot1")
    contact = Vector((toe(1).x, TOES, 0))
    pose.place("shin1", ankle, contact - FOOT @ (toe(1) - ankle))
    for side in (-1, 1):
        pose.delta[f"foot{side}"] = FOOT.copy()
    return pose


def animate(rig):
    lowest = solve(lambda a: plank(rig, a).head("arm1").z - BOTTOM, 0, 30)
    middle = plank(rig, lowest + 9)
    hands = middle.head("arm1").y
    reach = (Pose(rig).length("arm1", "forearm1") + Pose(rig).length("forearm1", "hand1")) * 0.975

    def straight(angle):
        shoulder = plank(rig, angle).head("arm1")
        wrist = Vector((HANDS, hands, FIST + 0.085))
        return (shoulder - wrist).length - reach

    highest = solve(straight, lowest, 40)
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.04, bottom=0.44, rise=0.52, end=0.9)
        pose = plank(rig, highest + (lowest - highest) * depth)
        for side in (-1, 1):
            pose.hold(side, (side * HANDS, hands, FIST), (0, 0, -1), (-side, 0, 0),
                      (side * 0.75, 1, 0.25))
        pose.key(frame)
    return []
