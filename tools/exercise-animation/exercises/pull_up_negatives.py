"""Start at chin clearance after the step-up. One descent, no unassisted reset."""

from pose import ease
from pulls import pull, station

NAME = "pull-up negatives"
VARIANT = "an overhand grip"
LOOP = False
PREVIEW = 0.4  # halfway down, before the empty hang at the end
FRAMES = 101
ACTIVE = {"lats"}


def animate(rig):
    for i in range(FRAMES):
        # Hold the top, lower for four seconds with short ramps into and out
        # of constant speed, then settle into a still hang.
        t = min(1, max(0, (i - 10) / 80))
        ramp = 0.16
        edge = min(t, 1 - t)
        distance = edge ** 2 / (2 * ramp) if edge < ramp else edge - ramp / 2
        distance /= 1 - ramp
        lift = 1 - distance if t < 0.5 else distance
        # Maintain a slight shoulder set even as the elbows straighten.
        pull(rig, i + 1, lift, 0.5 + 0.5 * ease(lift / 0.4))
    return station()
