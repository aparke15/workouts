"""Walking lunge: two alternating strides that travel forward, then a standing finish.

It plays once and holds the finish. Looping would have to slide the planted
feet back or jump the lifter back to the start.
"""

from pose import Pose, ease, lerp
from squats_pose import SIDES, STANDING, Foot, curve, hang, trunk_lean

NAME = "walking lunge"
VARIANT = "dumbbells"
FRAMES = 121  # 6 s
LOOP = False
PREVIEW = 0.28  # the bottom of the first lunge
ACTIVE = {"quads", "glutes"}

LEFT, RIGHT = 1, -1
TRACK = 0.11  # each foot keeps to its own rail, hip-width apart
TOE_OUT = -5  # cancels part of the shoe's own turn
STRIDE = 0.88
START = STRIDE  # centres the travel on the origin
LOW = 0.51  # front thigh level, rear knee just above the floor

# Seconds at which each foot leaves the floor and lands again.
STEPS = {LEFT: [(0.3, 0.95, 0, 1), (4.15, 5.1, 1, 2)], RIGHT: [(2.05, 3.05, 0, 2)]}
# Distance travelled by the hips and their height.
TRAVEL = [(0.2, -0.01), (0.95, 0.48), (1.6, 0.51), (1.75, 0.51), (2.2, 0.79), (3.05, 1.37),
          (3.7, 1.39), (3.85, 1.39), (4.3, 1.67), (5.3, 1.75)]
HEIGHT = [(0.2, STANDING), (0.95, 0.78), (1.6, LOW), (1.75, LOW), (2.2, 0.77), (2.45, 0.885), (3.05, 0.77),
          (3.7, LOW), (3.85, LOW), (4.3, 0.77), (4.75, 0.895), (5.3, STANDING)]
SWAY = [(0.1, 0), (0.45, RIGHT), (1.1, 0), (2.0, 0), (2.5, LEFT), (3.2, 0), (4.1, 0), (4.6, RIGHT), (5.2, 0)]
LEAN = [(0.2, 2), (1.6, 8), (1.75, 8), (2.3, 11), (2.7, 4), (3.7, 8), (3.85, 8), (4.4, 11), (5.3, 2)]
# Rear heel lift in the split stance, until the foot pushes off.
HEELS = {LEFT: [(3.0, 0), (3.7, 52), (3.85, 52), (4.15, 48)], RIGHT: [(0.6, 0), (1.6, 52), (1.75, 52), (2.05, 48)]}


def animate(rig):
    feet = {side: Foot(rig, side, TRACK, TOE_OUT) for side in SIDES}

    def hips(t):
        pose = Pose(rig)
        trunk_lean(pose, curve(LEAN, t))
        pose.hips((0.022 * curve(SWAY, t), START - curve(TRAVEL, t), curve(HEIGHT, t)))
        return pose

    def foot(side, t, pose):
        plant = 0
        for leave, land, origin, target in STEPS[side]:
            if leave < t < land:
                # Peel off the toes, pass beside the other leg and set the whole foot down.
                u = (t - leave) / (land - leave)
                push = feet[side].heel(hips(leave).head(f"thigh{side}"), START - origin * STRIDE, 0,
                                       curve(HEELS[side], leave))
                lift = 0.1 * (ease(u / 0.3) if u < 0.5 else 1 - ease((u - 0.5) / 0.5))
                return feet[side].place(START - lerp(origin, target, ease((u / 0.9) ** 0.75)) * STRIDE, lift,
                                        lerp(push, 0, ease(u / 0.75)))
            if t >= land:
                plant = target
        heel = 0 if t >= STEPS[side][-1][1] else curve(HEELS[side], t)
        y = START - plant * STRIDE
        return feet[side].place(y, 0, feet[side].heel(pose.head(f"thigh{side}"), y, 0, heel))

    attachments = None
    for frame in range(1, FRAMES + 2):
        t = (frame - 1) / 20
        pose = hips(t)
        for side in SIDES:
            ankle, turn = foot(side, t, pose)
            pose.leg(side, ankle, feet[side].direction, turn)
        held = {side: hang(pose, side, out=0.085) for side in SIDES}
        pose.key(frame)
        if attachments is None:
            attachments = [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", held[side])) for side in SIDES]
    return attachments
