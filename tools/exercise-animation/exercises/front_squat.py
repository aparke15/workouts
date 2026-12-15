"""Front squat with the arms crossed: bar on the front delts, elbows level with it.

The rig has rigid fists and no moving collarbone, so it can't open the hands or
bring the shoulders forward for a clean grip. The how-to allows either grip.
"""

from mathutils import Vector

from pose import lerp, rep, transform
from squats_pose import SIDES, STANDING, squat, trunk_point

NAME = "front squat"
VARIANT = "arms crossed"
FRAMES = 72
ACTIVE = {"quads", "glutes"}

BAR = Vector((0, -0.132, 1.494))  # rest-pose trunk frame, on the front delts below the chin
HAND = 0.12  # each fist sits on top of the bar, inside the opposite shoulder
LOAD = 50  # kg
BOTTOM = 0.465


def animate(rig):
    def arms(pose):
        trunk = pose.delta["spine"]
        for side in SIDES:
            # One forearm lies across the top of the other, so its fist and elbow ride higher.
            lift, rise = 0.4 * side, 0.05 + 0.018 * side
            pose.hold(side, trunk_point(pose, BAR + Vector((-side * HAND, 0, rise))),
                      trunk @ Vector((-side * 0.45, 0.9, 0)), trunk @ Vector((0, 0, -1)),
                      trunk @ Vector((side * 0.5, -1, lift)))

    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.46, rise=0.53, end=0.93)
        pose = squat(rig, lerp(STANDING, BOTTOM, depth), lerp(1, 24, depth), arms, stance=0.21, toe_out=15,
                     loads=lambda pose: [(LOAD, trunk_point(pose, BAR))])
        pose.key(frame)
        if attachments is None:
            # The shoulders carry the bar. The hands only keep it there.
            bar = transform(pose.delta["spine"], trunk_point(pose, BAR))
            attachments = [("barbell", "spine", pose.placement("spine", bar))]
    return attachments
