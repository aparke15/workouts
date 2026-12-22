"""Bulgarian split squat: rear instep on a bench, dumbbells hanging at the sides."""

from mathutils import Vector

from pose import Pose, lerp, rep, rotation, transform

NAME = "bulgarian split squat"
VARIANT = "dumbbells"
FRAMES = 72
ACTIVE = {"quads", "glutes"}

FRONT, REAR = -1, 1  # sides of the working and the elevated leg
WORKING_SIDE = FRONT
FRONT_ANKLE = Vector((-0.12, -0.42, 0.09))
PAD = 0.443  # bench top, with the pad slightly compressed
# The laces rest on the pad, toes pointing back. This rotation brings the
# forefoot's upper surface level, and LACES is a rest-pose point on it.
REAR_FOOT = rotation("X", 151.4)
LACES = Vector((0.147, -0.12, 0.077))
REAR_X = 0.12
HIPS_TOP = Vector((0, -0.07, 0.815))
HIPS_BOTTOM = Vector((0, 0.0, 0.545))


def animate(rig):
    rest = Pose(rig)
    laces = REAR_FOOT @ (LACES - rest.rest("foot1"))  # from the ankle, once the foot is turned
    rear_ankle = Vector((REAR_X, 0.355, PAD - laces.z))
    contact = rear_ankle + laces
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.45, rise=0.53, end=0.92)
        pose = Pose(rig)
        pose.turn(rotation("X", lerp(5, 13, depth)))
        pose.hips(HIPS_TOP.lerp(HIPS_BOTTOM, depth))
        pose.leg(FRONT, FRONT_ANKLE, (-0.15, -1, 0), rotation("Z", FRONT * 6))
        pose.leg(REAR, rear_ankle, (0.05, -0.6, -1), REAR_FOOT)
        dumbbells = []
        for side in (-1, 1):
            # Arms hang straight down from the shoulders, palms facing in.
            shoulder = pose.head(f"arm{side}")
            grip = shoulder + Vector((side * 0.075, 0, -0.665))
            pose.hold(side, grip, (0, 0, -1), (-side, 0, 0), (side * 0.2, 1, 0))
            dumbbells.append((side, transform(rotation("Z", 90), grip)))
        pose.key(frame)
        if attachments is None:
            attachments = [("bench", None, transform(rotation("Z", 90), (0, contact.y + 0.045, 0)))]
            attachments += [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", world))
                            for side, world in dumbbells]
    return attachments
