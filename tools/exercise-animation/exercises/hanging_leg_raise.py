"""From a quiet hang to a high pike. Finish with posterior pelvic tilt."""

from pose import ease, rep
from pulls import hang, legs, station

NAME = "hanging leg raise"
FRAMES = 88
ACTIVE = {"abs"}


def animate(rig):
    for i in range(FRAMES + 1):
        lift = rep(i / FRAMES, start=0.06, bottom=0.43, rise=0.52, end=0.94)
        # Let the thighs lead, then roll the pelvis up under the ribs.
        curl = ease((lift - 0.22) / 0.78)
        pose = hang(rig, curl=curl)
        legs(pose, 97 * lift + 26 * curl)
        pose.key(i + 1)
    return station()
