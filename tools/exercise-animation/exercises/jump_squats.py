"""Continuous jump squats: each landing is absorbed straight into the next squat.

The hips follow free fall while the feet are off the floor, so the flight is
as long as its height allows.
"""

import math

from mathutils import Vector

from pose import Pose, ease, lerp, periodic, rotation
from squats_pose import MIDFOOT, SIDES, Foot, balanced, curve, hermite, trunk_lean

NAME = "jump squats"
FRAMES = 42  # 2.1 s, starting at touchdown
ACTIVE = {"quads", "glutes"}

STANCE = 0.205
TOE_OUT = 10
# Seconds from touchdown.
ABSORBED, BOTTOM, DRIVE, TAKEOFF, CYCLE = 0.2, 1.0, 1.15, 1.65, FRAMES / 20
FLIGHT = CYCLE - TAKEOFF
GRAVITY = 9.81
LANDING, SOFT, DEEP, TIPTOE = 0.92, 0.75, 0.5, 0.995  # hip joint heights in metres
LAUNCH = (LANDING - TIPTOE) / FLIGHT + GRAVITY * FLIGHT / 2
IMPACT = LAUNCH - GRAVITY * FLIGHT
BALL = 0.6  # share of the way from mid-foot to the toes that the balance shifts on tiptoe

LEAN = [(0, 14), (0.1, 24), (0.46, 39), (0.56, 37), (0.78, 4), (0.89, 2)]
# Arm angle forward of vertical: back on the way down, up with the jump.
ARMS = [(0, 72), (0.12, 25), (0.42, -48), (0.56, -46), (0.75, 112), (0.86, 140)]
# Heel lift while the shoes are loaded. Any more the legs need at takeoff is solved.
# Roll up onto the toes before the fast knee extension so the interpolated
# shoes also clear the ground between the last two planted samples.
HEEL = [(0, 20), (0.13, 0), (1.4, 0), (TAKEOFF, 40), (TAKEOFF + 0.2, 6), (CYCLE, 20)]


def height(t):
    if t >= TAKEOFF:
        air = t - TAKEOFF
        return TIPTOE + LAUNCH * air - GRAVITY * air * air / 2
    if t < ABSORBED:
        return hermite((0, LANDING), (ABSORBED, SOFT), IMPACT, -0.45, t)
    if t < BOTTOM:
        return hermite((ABSORBED, SOFT), (BOTTOM, DEEP), -0.45, 0, t)
    if t < DRIVE:
        return DEEP
    return hermite((DRIVE, DEEP), (TAKEOFF, TIPTOE), 0, LAUNCH, t)


def animate(rig):
    feet = {side: Foot(rig, side, STANCE, TOE_OUT) for side in SIDES}
    middle = -feet[1].direction.y * MIDFOOT
    ball = lerp(middle, feet[1].toe, BALL)

    def legs(t, hip):
        """Heel lift and height of the shoes for a hip joint position."""
        heel = curve(HEEL, t)
        if t < TAKEOFF:
            return feet[1].heel(hip, 0, 0, heel), 0.0
        # In the air the feet trail the hips, then reach for the floor with soft knees.
        def drop(pitch, z):
            ankle, _ = feet[1].place(0, 0, pitch)
            return z - ankle.z

        hang = lerp(drop(takeoff, TIPTOE), drop(HEEL[0][1], LANDING), ease((t - TAKEOFF) / FLIGHT))
        pitch = lerp(takeoff, heel, ease((t - TAKEOFF) / 0.1))
        return pitch, max(0.0, height(t) - hang - feet[1].place(0, 0, pitch)[0].z)

    takeoff = HEEL[3][1]
    for frame in range(1, FRAMES + 2):
        t = (frame - 1) / 20 % CYCLE
        phase = t / CYCLE
        swing = rotation("X", -periodic(ARMS, phase))

        def build(back):
            pose = Pose(rig)
            trunk_lean(pose, periodic(LEAN, phase))
            pose.hips((0, back, height(t)))
            pitch, lift = legs(t, pose.head("thigh1"))
            for side in SIDES:
                ankle, turn = feet[side].place(0, lift, pitch)
                pose.leg(side, ankle, feet[side].direction, turn)
                direction = swing @ Vector((side * 0.1, 0, -1)).normalized()
                pose.hold(side, None, direction, (-side, 0, 0), swing @ Vector((side * 0.3, 1, 0)),
                          wrist=pose.head(f"arm{side}") + direction * 0.565)
            return pose

        tiptoe = min(1, curve(HEEL, t) / 20) if t < TAKEOFF else 1
        # The straighter the legs, the less room the hips have to move back.
        room = lerp(0.35, 0.04, min(1, (height(t) - DEEP) / (TIPTOE - DEEP)))
        balanced(build, None, lerp(middle, ball, tiptoe), -0.12, room).key(frame)
    return []
