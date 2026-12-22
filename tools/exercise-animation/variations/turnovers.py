"""Pull to the lower chest, roll over the support, then press to lockout."""

from mathutils import Vector

from pose import Pose, ease, rep
from pulls import station
from pulls_props import BAR
from squats_pose import curve
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .hangs import ring, together


def turnover(rig, t, *, rings=False, dip=False):
    z = 1.43 if dip else BAR
    # Keep the same low support position for both the straight-bar dip
    # and the press out of a bar muscle-up.
    a = 1 - 0.284 * stroke(t) if dip else rep(t, 0.041, 0.434, 0.53, 0.973)
    keys = (0, 0.26, 0.42, 0.546, 0.636, 0.716, 1)

    def path(*vals):
        return curve(list(zip(keys, vals, strict=True)), a)

    if rings:
        width = path(0.252, 0.254, 0.263, 0.279, 0.297, 0.304, 0.288)
        shoulder_y = path(0.047, 0.154, 0.231, 0.172, -0.017, -0.193, -0.052)
        rise = path(-0.668, -0.34, -0.057, 0.113, 0.237, 0.341, 0.681)
        pitch = path(-4, -13, -19, -10, 6, 25, 9)
        roll = path(151, 147, 137, 110, 65, 21, 0)
    else:
        width = 0.319
        shoulder_y = path(0.059, 0.249, 0.347, 0.298, 0.126, -0.103, 0.086)
        rise = path(-0.675, -0.337, -0.056, 0.127, 0.247, 0.36, 0.676)
        pitch = path(-4, -19, -23, -7, 22, 43, 13)
        roll = path(0, 8, 23, 59, 103, 144, 173)
    p = Pose(rig)
    p.turn(rx(pitch))
    p.bend("head", rx(-pitch * 0.47))
    p.place("spine", (0, 0, 1.49), (0, shoulder_y, z + rise))
    leg = (path(-6, -12, -21, -24, -21, -9, -6) if rings else
           path(-6, -14, -21, -27, -31, -29, -11))
    together(p, leg, leg + 4, leg + 26)
    f = Frame(p, [] if rings or dip else station())
    for s in SIDES:
        pole = (s * path(0.95, 0.71, 0.63, 0.61, 0.52, 0.365, 0.25),
                path(-0.573, -0.46, -0.17, 0.36, 0.86, 1, 1),
                path(-0.19, -0.68, -1, -1, -0.54, -0.06, 0.02))
        if rings:
            yaw = -90 - 38 * rep(a, 0.305, 0.537, 0.667, 0.86) + 17 * ease((a - 0.78) / 0.22)
            turn = rx(-roll) @ rz(s * yaw)
        else:
            turn = rx(roll) @ ry(180)
        grip = Vector((s * width, 0, z))
        bone = p.bones[f"hand{s}"]
        direction = turn @ (bone.tail_local - bone.head_local)
        p.hold(s, grip, direction, turn @ -Y, pole, forearm_roll=s * (42 if rings else 63))
        if rings:
            lean = -39 * ease((a - 0.10) / 0.288) + 13 * ease((a - 0.763) / 0.217)
            ring(f, s, (s * 0.44, 0, BAR + 1.06), yaw=s * yaw, lean=lean)
    if dip:
        for s in SIDES:
            f.rail(s * 0.572, 0, z)
        f.tube((-0.573, 0, z), (0.573, 0, z))
    return f


add("straight bar dips", turnover, dip=True, frames=77, az=64, el=14)
add("muscle ups", turnover, frames=109, az=63, el=8)
add("ring muscle-up", turnover, rings=True, frames=112, az=61, el=8)
