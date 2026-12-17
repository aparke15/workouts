"""A quicker leg-led drive and a patient, hands-first return."""

import math

from pose import IDENTITY, ease, lerp, rotation, transform
from .conditioning import SIDES, cycle, fixed, shoe

NAME = "rowing machine"
FRAMES = 54
ACTIVE = {"upper back"}
ANKLE_Z, SEAT_Z = 0.23, 0.396
GRIP_Z = 0.84
BOARD = -43


def stroke(t):
    """Return carriage station, forward lean, handle station, wrist slope and arm pull."""
    i = t * FRAMES
    legs = ease(i / 13) - ease((i - 32) / 22)
    body = ease((i - 8) / 9) - ease((i - 24) / 10)
    pull = ease((i - 12) / 6) - ease((i - 18) / 8)
    seat = lerp(0.4, 0.76, legs)
    lean = lerp(19, -14, body)
    # The pelvis rides flat on the seat. Rotate the trunk above it. While the
    # arms are long the handle moves with the shoulders on a level chain.
    angle = math.radians(lean)
    shoulder_y = seat - 0.46 * math.sin(angle)
    shoulder_z = 0.54 + 0.107 + 0.46 * math.cos(angle)
    drop = shoulder_z - GRIP_Z
    reach = math.sqrt((0.599 + 0.085) ** 2 - drop ** 2)
    return seat, lean, shoulder_y - lerp(reach, 0.247, pull), lerp(drop / reach, -0.17, pull), pull


def movement(pose, t):
    seat, lean, bar, slope, pull = stroke(t)
    for side in SIDES:
        pose.bend(f"scapula{side}", rotation("Z", side * 10 * pull))
    pose.bend("spine", rotation("X", lean))
    pose.delta["head"] = rotation("X", lean * 0.45)
    pose.hips((0, seat, 0.54))
    for side in SIDES:
        pose.leg(side, (side * 0.133, 0, ANKLE_Z), (side * 0.06, -0.5, 1), shoe(side, BOARD))
        pose.hold(side, (side * 0.22, bar, GRIP_Z), (0, -1, -slope), (0, 0, -1),
                  (side * 0.32, 1, -0.55))
    return [fixed("rowing-erg"),
            ("sliding-seat", "pelvis", transform(IDENTITY, (0, seat, SEAT_Z))),
            ("row-grip", "hand1", transform(IDENTITY, (0, bar, GRIP_Z)))]


def animate(rig):
    return cycle(rig, FRAMES, movement)
