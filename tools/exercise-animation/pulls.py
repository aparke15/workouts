"""Contact constraints shared by fixed-bar hangs, rows and neutral grips."""

import math

from mathutils import Matrix, Vector

from pose import Pose, REACH_LIMIT, REST_PALM, lerp, rotation
from pulls_props import BAR, ORIGIN


def grasp(pose, side, target, hand, elbow, limit=REACH_LIMIT, pronated=False, forearm_roll=None, **kwargs):
    """Use the actual flat handle axis of the fist, including the rest wrist offset."""
    bone = pose.bones[f"hand{side}"]
    direction = hand @ (bone.tail_local - bone.head_local)
    pose.hold(side, target, direction, hand @ REST_PALM, elbow, limit=limit,
              pronated=pronated, forearm_roll=forearm_roll, **kwargs)


def neutral_dumbbell(pose, side, upper, lower):
    """Swing from the shoulder and elbow, keeping the thumb end of the shaft leading."""
    shoulder = pose.head(f"arm{side}")
    elbow = shoulder + upper @ Vector((0, 0, -pose.length("arm1", "forearm1")))
    wrist = elbow + lower @ Vector((0, 0, -pose.length("forearm1", "hand1")))
    hand = lower @ rotation("Z", -side * 90)
    joint = f"hand{side}"
    grip = wrist + hand @ (pose.grip(side) - pose.rest(joint))
    grasp(pose, side, grip, hand, elbow - shoulder)
    return "dumbbell", joint, Matrix.Translation(pose.grip(side))


def reach(pose, limit=REACH_LIMIT):
    """Nearly straight, keeping a definite direction at the elbow (Pose.reach)."""
    return limit * (pose.length("arm1", "forearm1") + pose.length("forearm1", "hand1"))


def station():
    return [("pull-up-bar", None, Matrix.Translation((0, 0, ORIGIN)))]


def hang(rig, lift=0, underhand=False, curl=0, down=0.65):
    """Lift the body between fixed grips. Keep the head clear on both sides of the apex."""
    pose = Pose(rig)
    width = 0.236 if underhand else 0.31
    hand = rotation("X" if underhand else "Y", 180)
    # The shoulder blades lower first. Anchor the new arm pivot to the same
    # world-space reach so the body rises while the grips stay on the rail.
    for side in (-1, 1):
        lower = rotation("Y", side * lerp(-14 if underhand else -3, 7, down))
        retract = rotation("Z", side * (16 if underhand else 12) * lift)
        pose.bend(f"scapula{side}", retract @ lower)
    # The fingers wrap the same rail for the entire rep. Solve the full hang
    # from one shoulder, mirrored across the bar, before bending either elbow.
    wrist = Vector((width, 0, BAR)) - hand @ (pose.grip(1) - pose.rest("hand1"))
    shoulder = pose.head("arm1")
    back = 0.06
    bottom = wrist.z - math.sqrt(reach(pose) ** 2 - (wrist.x - shoulder.x) ** 2 - (wrist.y - back) ** 2)
    # Leave room for the forearms as the chin clears the bar. The narrower
    # underhand grip needs more depth. Keep the gaze forward as the torso tips back.
    arc = math.sin(math.pi * lift)
    shoulder.y = lerp(back, 0.36 if underhand else 0.32, lift) + 0.08 * arc
    shoulder.z = lerp(bottom, BAR - 0.10, lift)
    pelvis = -5 - 35 * curl
    trunk = -4 - (20 if underhand else 17) * lift - 9 * arc - 4 * curl
    pose.turn(rotation("X", pelvis))
    pose.bend("spine", rotation("X", trunk - pelvis))
    pose.bend("head", rotation("X", 11 * lift + 5 * arc))
    pose.place("scapula1", pose.rest("arm1"), shoulder)
    # Let the wrist follow the forearm around the rail, with neither
    # translation along the bar nor a change of grip.
    roll = -17 * lift - 4 * arc
    hand = rotation("X", roll) @ hand
    for side in (-1, 1):
        # Start the underhand pull with the shoulders free to rise.
        # Draw the elbows in toward the ribs as they bend.
        pole = ((side * lerp(1.2, 0.13, lift), -1, -0.45 - lift) if underhand else
                (side * (0.92 - 0.24 * lift), -0.58, -0.2 - lift))
        grasp(pose, side, (side * width, 0, BAR), hand, pole)
    return pose


def legs(pose, flex=0):
    """Keep the legs together, knees soft and toes long. Flexion is in world space."""
    for side in (-1, 1):
        thigh = rotation("X", -6 - flex)
        shin = rotation("X", 3) @ thigh
        pose.delta[f"thigh{side}"] = thigh
        pose.delta[f"shin{side}"] = shin
        pose.delta[f"foot{side}"] = shin @ rotation("X", 18) @ rotation("Z", -side * 9)


def pull(rig, frame, lift, down, underhand=False):
    pose = hang(rig, lift, underhand, down=down)
    legs(pose)
    pose.key(frame)
