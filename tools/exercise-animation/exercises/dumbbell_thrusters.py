"""Dumbbell thruster: front-rack squat, then the leg drive carries the weights overhead."""

from mathutils import Vector

from pose import ease, lerp, transform
from squats_pose import SIDES, STANDING, mix, squat

NAME = "dumbbell thrusters"
FRAMES = 60
ACTIVE = {"quads", "front delts"}

LOAD = 12  # kg in each hand
BOTTOM = 0.47
# Wrists relative to the shoulder joints, outward, back and up. In the rack the
# rear head of each dumbbell rests on the shoulder with the elbow in front.
RACK = (0.01, -0.197, 0.075)
OVERHEAD = (0.0, 0.0, 0.584)


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES
        depth = ease((phase - 0.02) / 0.36) if phase < 0.4 else 1 - ease((phase - 0.41) / 0.19)
        # The press starts as the hips finish extending and ends just after them.
        press = ease((phase - 0.53) / 0.19) if phase < 0.74 else 1 - ease((phase - 0.76) / 0.2)
        held = {}

        def arms(pose):
            pose.elevate(11 * press)
            frame_of = pose.delta["spine"]
            for side in SIDES:
                offset = mix(RACK, OVERHEAD, press)
                # Forward around the face on the way up, then back over the shoulder.
                offset.y -= 0.05 * 4 * press * (1 - press)
                wrist = pose.head(f"arm{side}") + frame_of @ Vector((side * offset.x, offset.y, offset.z))
                pose.hold(side, None, frame_of @ mix((0, 0.5, 0.87), (0, 0.02, 1), press),
                          frame_of @ Vector((-side, 0, 0)),
                          frame_of @ mix((side * 0.15, -1, -0.5), (side * 0.6, -1, 0), press), wrist=wrist)
                grip = pose.point(f"hand{side}", pose.grip(side))
                held[side] = transform(pose.delta[f"hand{side}"], grip)

        pose = squat(rig, lerp(STANDING, BOTTOM, depth), lerp(1, 26, depth), arms, stance=0.21, toe_out=14,
                     loads=lambda pose: [(LOAD, held[side].translation) for side in SIDES])
        pose.key(frame)
        if attachments is None:
            attachments = [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", held[side])) for side in SIDES]
    return attachments
