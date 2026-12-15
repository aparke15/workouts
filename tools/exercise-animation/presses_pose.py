"""Set-ups shared by the pressing demos."""

from mathutils import Vector

from pose import Pose, rotation

# The same flat-bench position as the barbell bench press.
SUPINE = rotation("X", -90)  # chest up, head toward +Y
PELVIS = Vector((0, -0.42, 0.577))
LOCKOUT = 0.99  # straight arms keep a hint of bend, so the elbows never flip


def supine(rig):
    """Lying on the flat bench with the feet planted."""
    pose = Pose(rig)
    pose.turn(SUPINE)
    pose.root = PELVIS.copy()
    for side in (-1, 1):
        hip = pose.head(f"thigh{side}")
        pose.leg(side, hip + Vector((side * 0.22, -0.4, -0.487)), (side * 0.55, -0.35, 1),
                 rotation("Z", side * 10))
    return pose


def seated(rig, setting, foot=0.46):
    """Sitting back against the adjustable bench, feet flat."""
    angle, hip, _ = setting
    pose = Pose(rig)
    pose.turn(rotation("X", angle - 90))
    pose.hips((0, 0, hip))
    for side in (-1, 1):
        pose.leg(side, (side * 0.2, -foot, 0.09), (side * 0.3, -0.6, 1), rotation("Z", side * 10))
    return pose


def arm_length(pose):
    return pose.length("arm1", "forearm1") + pose.length("forearm1", "hand1")


def overhead(pose, grip_x, grip_y, hand=0.085):
    """Height of a straight-arm grip above world (grip_x, grip_y) with the hands vertical."""
    shoulder = pose.head("arm1")
    reach = arm_length(pose) * LOCKOUT
    return shoulder.z + (reach ** 2 - (grip_x - shoulder.x) ** 2 - (grip_y - shoulder.y) ** 2) ** 0.5 + hand


def mirrored(side, point):
    return Vector((side * point[0], point[1], point[2]))


def press(pose, down, top, depth):
    """Dumbbell grip and upper arm direction for the left arm, between lockout and the bottom.

    The upper arm sweeps from `down` to its lockout direction and the forearm
    from vertical to its own. The bells follow a natural inward arc and the
    forearms stay stacked, which a straight grip path would not manage.
    """
    shoulder = pose.head("arm1")
    pose.hold(1, top, (0, 0, 1), (0, -1, 0), down)
    elbow = pose.head("forearm1")
    upper = (elbow - shoulder).normalized()
    fore = (pose.head("hand1") - elbow).normalized()
    arm = upper.slerp(down, depth)
    wrist = (shoulder + arm * pose.length("arm1", "forearm1")
             + fore.slerp(Vector((0, 0, 1)), depth) * pose.length("forearm1", "hand1"))
    hand = pose.hand_rotation(1, (0, 0, 1), (0, -1, 0))
    return wrist + hand @ (pose.grip(1) - pose.rest("hand1")), arm
