"""Raise the chest by drawing the blades down and together, then release."""

from grips import straight_hang
from pose import rep
from pulls import legs, station

NAME = "scapular pull ups"
FRAMES = 72
ACTIVE = {"lats", "traps"}


def animate(rig):
    for i in range(FRAMES + 1):
        pose = straight_hang(rig, rep(i / FRAMES, start=0.06, bottom=0.4, rise=0.55, end=0.94))
        legs(pose)
        pose.key(i + 1)
    return station()
