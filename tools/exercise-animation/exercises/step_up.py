"""Step-up: the lead foot stays on the bench while that leg lifts and lowers the body."""

from mathutils import Vector

from pose import Pose, lerp, rotation, transform
from squats_pose import SHOE_YAW, SIDES, Foot, balanced, curve, hang, trunk_lean

NAME = "step-up"
VARIANT = "dumbbells"
FRAMES = 84  # 4.2 s, slower on the way down
ACTIVE = {"quads", "glutes"}

LEAD, TRAIL = -1, 1
WORKING_SIDE = LEAD
TRACK = 0.1
TOP = 0.44  # bench pad, a little below the knee
LEAD_Y = 0.056  # flat ankle that centres the sole on the pad, with the bench at the origin
FLOOR_Y = 0.46
LOAD = 12  # kg in each hand

UP, DOWN, END = 0.95, 3.15, FRAMES / 20  # the trailing foot leaves and meets the floor
# Balance point: over the floor foot, then over the bench foot before the floor foot leaves.
WEIGHT = [(0.05, 0.3), (UP, 0.05), (1.7, 0.0), (2.2, 0.0), (2.5, 0.01), (DOWN, 0.06), (END, 0.3)]
HEIGHT = [(0.1, 0.9), (0.5, 0.905), (UP, 0.955), (1.75, TOP + 0.906), (2.25, TOP + 0.906), (DOWN, 0.955), (3.65, 0.905), (END, 0.9)]
LEAN = [(0.05, 3), (0.8, 24), (1.65, 3), (2.2, 3), (2.95, 23), (3.3, 23), (END, 3)]
SWAY = [(0.2, 0), (UP, 0.04), (1.6, 0.0), (2.25, 0.0), (2.6, 0.04), (DOWN, 0.04), (3.9, 0)]
# Trailing foot: distance of its flat ankle behind the bench centre, height and heel lift.
BACK = [(UP, FLOOR_Y), (1.25, 0.43), (1.7, LEAD_Y), (2.25, LEAD_Y), (2.7, 0.43), (DOWN, FLOOR_Y)]
RISE = [(UP, 0), (1.42, TOP + 0.07), (1.5, TOP + 0.07), (1.75, TOP), (2.2, TOP), (2.4, TOP + 0.05), (2.46, TOP + 0.05), (DOWN, 0)]
HEEL = [(0.2, 0), (UP, 38), (1.6, 0), (2.3, 0), (2.9, 34), (DOWN, 34), (3.7, 0)]


def animate(rig):
    feet = {side: Foot(rig, side, TRACK, -SHOE_YAW) for side in SIDES}
    attachments = None
    for frame in range(1, FRAMES + 2):
        t = (frame - 1) / 20 % END
        held = {}

        def build(y):
            pose = Pose(rig)
            trunk_lean(pose, curve(LEAN, t))
            pose.hips((LEAD * curve(SWAY, t), y, curve(HEIGHT, t)))
            for side in SIDES:
                foot = feet[side]
                if side == LEAD:
                    ankle, turn = foot.place(LEAD_Y, TOP)
                elif UP < t < DOWN:
                    ankle, turn = foot.place(curve(BACK, t), curve(RISE, t), curve(HEEL, t))
                else:
                    ankle, turn = foot.place(FLOOR_Y, 0, foot.heel(pose.head(f"thigh{side}"), FLOOR_Y, 0,
                                                                   curve(HEEL, t)))
                pose.leg(side, ankle, foot.direction, turn)
                held[side] = hang(pose, side, out=0.085)
            return pose

        low = curve([(0.2, 0.15), (UP, 0.1), (1.7, 0.0), (2.2, 0.0), (DOWN, 0.1), (4, 0.15)], t)
        high = curve([(0.2, 0.42), (UP, 0.36), (1.7, 0.12), (2.2, 0.12), (DOWN, 0.36), (4, 0.42)], t)
        pose = balanced(build, lambda pose: [(LOAD, held[side].translation) for side in SIDES],
                        curve(WEIGHT, t), low, high)
        pose.key(frame)
        if attachments is None:
            attachments = [("bench", None, transform(rotation("Z", 90), Vector()))]
            attachments += [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", held[side])) for side in SIDES]
    return attachments
