"""Grip positions and motion templates for shrugs, hangs, curls and raises."""

import math

import numpy as np
from mathutils import Matrix, Vector

from pose import FOREARM_TWIST, REST_PALM, Pose, STRAIGHT, align, lerp, rep, rotation
from pulls import BAR, grasp, reach
from skin import Skin


def load(pose, prop):
    """Place a rigid bar through both fists, or one weight in each hand."""
    if prop == "barbell":
        center = pose.point("hand1", pose.grip(1))
        center.x = 0
        return [(prop, "hand1", pose.placement("hand1", Matrix.Translation(center)))]
    return [(prop, f"hand{side}", Matrix.Translation(pose.grip(side))) for side in (-1, 1)]


def arm_arc(pose, side, upper, lower, hand, twist=0):
    """Author the rotations directly when the elbow arc is already known.

    The arm and forearm are slightly splayed in the bind pose. Align them
    to the down axis first so a change in grip width cannot roll the biceps
    when the elbow passes through near-extension.
    """
    arm, forearm, fist = f"arm{side}", f"forearm{side}", f"hand{side}"
    down = (0, 0, -1)
    upper_rest = align(pose.rest(forearm) - pose.rest(arm), REST_PALM, down, REST_PALM)
    lower_rest = align(pose.rest(fist) - pose.rest(forearm), REST_PALM, down, REST_PALM)
    pose.delta[arm] = upper @ upper_rest
    pose.delta[forearm] = lower @ rotation("Z", -side * twist * FOREARM_TWIST) @ lower_rest
    pose.delta[fist] = hand


def bench_seat(rig):
    """Sit at the front of a flat bench, keeping both shoes planted."""
    pose = Pose(rig)
    pose.hips((0, 0, 0.58))
    skin = Skin(rig)
    for _ in range(4):
        for side in (-1, 1):
            pose.leg(side, (side * 0.116, -0.455, 0.09), (side * 0.035, -0.55, 1))
        points = skin.posed(pose)
        # Only the part of the thighs over the pad can touch it. Allow
        # one millimetre of compression at the lowest point of contact.
        pad = (np.abs(points[:, 0]) <= 0.14) & (points[:, 1] >= -0.18)
        pose.root.z += 0.439 - float(points[pad, 2].min())
    return pose, [("bench", None, Matrix.Translation((0, 0.4, 0)))]


def shrug(rig, frames, prop, width, depth=0):
    """Elevate the shoulder blades. Keep the load on the same vertical line."""
    for i in range(frames + 1):
        lift = rep(i / frames, start=0.055, bottom=0.36, rise=0.53, end=0.95)
        pose = Pose(rig)
        pose.elevate(lerp(-1.5, 15, lift))
        for side in (-1, 1):
            shoulder = pose.head(f"arm{side}")
            drop = math.sqrt(reach(pose, STRAIGHT) ** 2 - (width - abs(shoulder.x)) ** 2 - depth ** 2)
            wrist = Vector((side * width, depth, shoulder.z - drop))
            if prop == "barbell":
                hand = rotation("X", math.degrees(math.atan2(depth, drop))) @ rotation("Z", side * 180)
            else:
                hand = rotation("Z", -side * 90)
            grip = wrist + hand @ (pose.grip(side) - pose.rest(f"hand{side}"))
            grasp(pose, side, grip, hand, (0, 1, 0), limit=STRAIGHT, pronated=prop == "barbell")
        pose.key(i + 1)
    return load(pose, prop)


def curl(rig, frames, prop, spread, *, reverse=False, seated=False, narrow=False):
    """A fixed elbow and a wide, narrow or reversed grip through the same arc."""
    pose, furniture = bench_seat(rig) if seated else (Pose(rig), [])
    for i in range(frames + 1):
        lift = rep(i / frames, start=0.045, bottom=0.42, rise=0.52, end=0.95)
        for side in (-1, 1):
            outward = rotation("Y", -side * spread)
            upper = rotation("X", -3 if seated else -13) @ outward
            flex = rotation("X", (-6 - 117 * lift) if seated else (-14 - 123 * lift))
            lower = rotation("Y", side * 9) if narrow else outward
            hand = flex @ rotation("Z", side * 180) if reverse else flex
            arm_arc(pose, side, upper, flex @ lower, hand, 180 if reverse else 0)
        pose.key(i + 1)
    return furniture + load(pose, prop)


def front_raise(rig, frames, prop):
    """Sweep softly bent arms forward with a constant overhand grip width."""
    pose = Pose(rig)
    for i in range(frames + 1):
        lift = rep(i / frames, start=0.045, bottom=0.41, rise=0.52, end=0.96)
        angle = lerp(12 if prop == "dumbbell" else 9, 84.5, lift)
        hand = rotation("X", -angle - 10)
        for side in (-1, 1):
            outward = rotation("Y", -side * (3 if prop == "barbell" else 1))
            arm_arc(pose, side, rotation("X", -angle) @ outward, hand @ outward,
                    hand @ rotation("Z", side * 180), 180)
        pose.key(i + 1)
    return load(pose, prop)


def straight_hang(rig, active):
    """Find the body's height from the fixed bar, with no elbow flexion or swing."""
    pose = Pose(rig)
    width = 0.29
    hand = rotation("Y", 180)
    for side in (-1, 1):
        # Start in a relaxed elevation and finish just below neutral.
        # Forcing the blades farther down rolls the cap under the raised arm.
        lower = rotation("Y", side * lerp(-13, 2, active))
        retract = rotation("Z", side * 5 * active)
        pose.bend(f"scapula{side}", retract @ lower)
    pose.bend("spine", rotation("X", -2.5 * active))
    pose.bend("head", rotation("X", 2.5 * active))
    shoulder = pose.head("arm1")
    wrist = Vector((width, 0, BAR)) - hand @ (pose.grip(1) - pose.rest("hand1"))
    rise = math.sqrt(reach(pose, STRAIGHT) ** 2 - (wrist - shoulder).xy.length_squared)
    pose.root.z += wrist.z - rise - shoulder.z
    for side in (-1, 1):
        grasp(pose, side, (side * width, 0, BAR), hand, (side * 0.92, -0.58, -0.2), limit=STRAIGHT)
    return pose
