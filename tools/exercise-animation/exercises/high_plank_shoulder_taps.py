"""High-plank shoulder tap: one fist to the opposite shoulder while the hips stay square."""

from mathutils import Vector

from core_pose import HighPlank, knuckles
from pose import ease

NAME = "high-plank shoulder taps"
FRAMES = 80  # one controlled tap per side
ACTIVE = {"abs"}

HANDS = 0.235
FEET = 0.25  # wider than the hips, to steady the body
SHIFT = 0.012  # weight over the supporting hand
TAP = Vector((0.187, -0.178, 1.502))  # fist centre as it touches the front of the tapped shoulder, rest-pose trunk frame


def tap(phase):
    if phase < 0.25:
        return ease((phase - 0.03) / 0.18)
    return 1 - ease((phase - 0.27) / 0.18)


def animate(rig):
    plank = HighPlank(rig, HANDS, FEET, hands_y=-0.5, extension=0.9955)
    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES % 1
        working = -1 if phase < 0.5 else 1
        own = phase % 0.5
        lift = tap(own)
        # The weight shifts just before the hand leaves and returns after it lands.
        load = ease(own / 0.16) if own < 0.25 else 1 - ease((own - 0.33) / 0.17)
        pose = plank.trunk(plank.incline, plank.shoulders + Vector((-working * SHIFT * load, 0, 0)))
        plank.legs(pose)
        knuckles(pose, -working, plank.grips[-working])
        floor = plank.grips[working]
        target = pose.point("spine", Vector((-working * TAP.x, TAP.y, TAP.z)))
        grip = floor.lerp(target, lift)
        trunk = pose.delta["spine"]
        # Arc clear of the floor and the supporting arm.
        grip += trunk @ Vector((0, -0.05, 0)) * (4 * lift * (1 - lift))
        down = Vector((0, 0, -1))
        direction = down.slerp(trunk @ Vector((-working, 0.13, 0.61)).normalized(), lift)
        palm = Vector((-working, 0, 0)).slerp(trunk @ Vector((0, 1, -0.1)).normalized(), lift)
        elbow = Vector((working * 0.35, 1, 0.1)).lerp(Vector((working * 0.9, 0, -0.09)), lift)
        pose.hold(working, grip, direction, palm, elbow)
        pose.key(frame)
    return []
