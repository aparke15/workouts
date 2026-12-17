"""Burpee without the push-up: squat, jump back to a plank, jump in, stand and jump."""

import math

from mathutils import Vector

from core_pose import TUCK, HighPlank, knuckles, monotone
from pose import Pose, ease, rotation, toe

NAME = "burpees"
VARIANT = "no push-up"
FRAMES = 80
ACTIVE = {"chest", "quads"}

HANDS, HANDS_Y = 0.29, -0.64
STANCE, TOE_OUT = 0.18, 12
PLANK_FEET = 0.16
TRUNK = 0.567  # hip joints to shoulder joints

# Phases: hands land, feet leave, feet land in the plank, and the way back.
DOWN, BACK, PLANK, IN, SQUAT, RISE = 0.21, 0.24, 0.345, 0.49, 0.595, 0.625
TAKEOFF, LAND = 0.765, 0.845

# Reach forward before lifting the heels. This leaves room for the thighs
# under the abdomen on both sides of the hop.
CROUCH = (HANDS_Y + 0.03, 0.70, 72)  # shoulder y, shoulder z and trunk pitch with the hands planted


def hips_of(y, z, pitch):
    a = math.radians(pitch)
    return y + TRUNK * math.sin(a), z - TRUNK * math.cos(a)


def animate(rig):
    plank = HighPlank(rig, HANDS, PLANK_FEET, hands_y=HANDS_Y)
    rest = Pose(rig)
    level = 90 - plank.incline
    hip_y, hip_z = hips_of(*CROUCH)
    turned = {side: rotation("Z", side * TOE_OUT) for side in (-1, 1)}
    toes = {}
    for side in (-1, 1):
        flat = Vector((side * STANCE, 0, 0.09)) + turned[side] @ (toe(side) - rest.rest(f"foot{side}"))
        toes[side] = Vector((flat.x, flat.y, 0.008))

    # Free phases key the hips, planted phases key the shoulders over the hands.
    y = [(0, 0.0), (0.04, 0.0), (0.13, 0.10), (DOWN, hip_y)]
    z = [(0, 0.905), (0.04, 0.905), (0.13, 0.60), (DOWN, hip_z)]
    lean = [(0, 0), (0.04, 0), (0.13, 42), (DOWN, CROUCH[2])]
    y2 = [(RISE, hip_y), (0.7, 0.07), (TAKEOFF, -0.06), (LAND, -0.04), (0.885, 0.06), (0.96, 0.0)]
    z2 = [(RISE, hip_z), (0.7, 0.68), (TAKEOFF, 0.985), (LAND, 0.955), (0.885, 0.8), (0.96, 0.905)]
    lean2 = [(RISE, CROUCH[2]), (0.7, 34), (TAKEOFF, 0), (LAND, 2), (0.885, 16), (0.96, 0)]
    heel = [(0, 0), (0.11, 0), (DOWN, 24), (BACK, 27)]
    heel2 = [(IN, 27), (SQUAT, 27), (RISE, 24), (0.7, 0), (0.725, 0), (TAKEOFF, 42), (0.805, 46),
             (LAND, 34), (0.87, 0)]
    arms = [(RISE, 8), (0.69, 55), (TAKEOFF - 0.01, 168), (LAND, 168), (0.97, 0)]

    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES % 1
        planted = DOWN <= phase <= RISE
        pose = Pose(rig)
        air = 0
        if planted:
            sy = [(BACK, CROUCH[0]), (PLANK, HANDS_Y), (IN, HANDS_Y), (SQUAT, CROUCH[0])]
            sz = [(BACK, CROUCH[1]), (PLANK, plank.shoulders.z), (IN, plank.shoulders.z), (SQUAT, CROUCH[1])]
            pitch = [(BACK, CROUCH[2]), (0.30, level + 4), (PLANK + 0.02, level), (IN - 0.01, level),
                     (0.535, level + 4), (SQUAT, CROUCH[2])]
            pose.turn(rotation("X", monotone(pitch, phase)))
            middle = (pose.rest("arm1") + pose.rest("arm-1")) / 2
            pose.place("spine", middle, (0, monotone(sy, phase), monotone(sz, phase)))
        else:
            first = phase < DOWN
            pose.turn(rotation("X", monotone(lean if first else lean2, phase)))
            if TAKEOFF < phase < LAND:
                u = (phase - TAKEOFF) / (LAND - TAKEOFF)
                air = 0.1 * 4 * u * (1 - u)
            pose.hips((0, monotone(y if first else y2, phase), monotone(z if first else z2, phase) + air))
        pose.bend("head", rotation("X", -0.35 * (90 - 90 * math.cos(math.radians(
            math.degrees(pose.delta["spine"].to_euler().x))))))

        # Feet: 0 under the hips, 1 in the plank, with a low hop between.
        if phase < 0.42:
            hop = min(1, max(0, (phase - BACK) / (PLANK - BACK)))
            away = ease(hop)
        else:
            hop = min(1, max(0, (phase - IN) / (SQUAT - IN)))
            away = 1 - ease(hop)
        lift = 0.072 * math.sin(math.pi * hop)
        tilt = monotone(heel if phase < 0.42 else heel2, phase)
        # Track over the turned-out shoes in the crouch, then straighten for the plank.
        outward = monotone([(0.11, 0.10), (DOWN, 0.25), (RISE, 0.25), (0.71, 0.10)], phase)
        for side in (-1, 1):
            squat = rotation("X", tilt) @ turned[side]
            foot = squat.to_quaternion().slerp(TUCK.to_quaternion(), away).to_matrix()
            contact = toes[side].lerp(plank.contacts[side], away) + Vector((0, 0, lift))
            sole = foot @ (toe(side) - rest.rest(f"foot{side}"))
            contact.z += air
            ankle = contact - sole
            pose.leg(side, ankle, (side * outward * (1 - away), -1 + 0.85 * away, -away), foot)

        for side in (-1, 1):
            if planted:
                knuckles(pose, side, plank.grips[side])
                continue
            shoulder = pose.head(f"arm{side}")
            swing = 0 if phase < DOWN else monotone(arms, phase)
            turn = rotation("X", -swing)
            reach = 0.665
            grip = shoulder + turn @ Vector((side * 0.06, 0, -reach))
            direction = turn @ Vector((0, 0, -1))
            if phase < DOWN:
                weight = ease((phase - 0.07) / (DOWN - 0.07))
            else:
                weight = 1 - ease((phase - RISE) / 0.06)
            grip = grip.lerp(plank.grips[side], weight)
            # The floor is out of reach until the shoulders come down.
            span = grip - shoulder
            grip = shoulder + span * min(1, 0.672 / span.length)
            pose.hold(side, grip, direction.lerp(Vector((0, 0, -1)), weight), (-side, 0, 0),
                      turn @ Vector((side * 0.35, 1, 0.1)))
        pose.key(frame)
    return []
