"""Hollow body hold: from flat on the back, press the lumbar down and lift into a shallow dish."""

from mathutils import Matrix, Vector

from core_pose import curl, settle
from equipment import SHOE_PROFILE, SHOE_YAW
from pose import Pose, ease, lerp, rotation, solve

NAME = "hollow body hold"
VARIANT = "arms overhead"
FRAMES = 72
LOOP = False  # one lift that settles into the hold
SETUP = 34
ACTIVE = {"abs"}

TILT = 17  # posterior pelvic tilt that presses the lumbar hollow into the floor
LIFT = 12  # rib cage above the floor: clears the shoulder blades, but more would peel the lumbar
NOD = 8
HEELS = 0.15  # shoes about six inches off the floor
ANKLES = 0.062  # half-width with the shoes together
POINT = 42  # degrees of plantar flexion in the hold
HANDS = 0.2


def animate(rig):
    rest = Pose(rig)
    # Once toe-out is cancelled, the back of each shoe ring is its lowest
    # point throughout the lift. Measure it from the ankle in shoe space.
    ankle_z = rest.rest("foot1").z
    heel = [Vector((0, y + radius, z - ankle_z)) for z, _, y, _, radius in SHOE_PROFILE]
    leg = (rest.length("thigh1", "shin1") + rest.length("shin1", "foot1")) * 0.996
    arm = (rest.length("arm1", "forearm1") + rest.length("forearm1", "hand1")) * 0.985
    for frame in range(1, FRAMES + 2):
        t = ease((frame - 3) / SETUP)
        # The pelvis tucks first, then the ribs and legs rise together.
        tuck = ease((frame - 3) / (SETUP * 0.7))
        pose = curl(rig, TILT * tuck, LIFT * t, NOD * t)
        pose.elevate(16)  # reach through the shoulder blades with the arms overhead
        pose.root.y = -0.1
        settle(pose)
        for side in (-1, 1):
            hip = pose.head(f"thigh{side}")

            def lying(angle):
                shin = rotation("X", -90 - angle)
                pitch = shin @ rotation("X", POINT * t)
                foot = pitch @ Matrix.Rotation(-side * SHOE_YAW, 3, "Z")
                across = side * ANKLES - hip.x
                ankle = hip + shin @ Vector((0, 0, -(leg ** 2 - across ** 2) ** 0.5)) + Vector((across, 0, 0))
                low = ankle.z + min((pitch @ point).z for point in heel)
                return ankle, foot, low - HEELS * t

            ankle, foot, _ = lying(solve(lambda a: lying(a)[2], -12, 40))
            pose.leg(side, ankle, (0, 0.1, 1), foot)
            # Arms by the ears carry on the line of the ribs.
            shoulder = pose.head(f"arm{side}")

            def overhead(angle):
                direction = rotation("X", angle) @ Vector((0, 1, 0))
                return direction, shoulder + direction * arm

            down = solve(lambda a: overhead(a)[1].z - 0.062, -60, 20)
            direction, wrist = overhead(lerp(down, LIFT + 2, t))
            wrist.x = side * HANDS
            pose.hold(side, None, direction, (-side, 0, 0), (side, -direction.z, direction.y), wrist=wrist)
        pose.key(frame)
    return []
