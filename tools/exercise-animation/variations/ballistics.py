"""Kettlebells rotate in the hand during the catch. The grip itself stays pinned."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, relaxed, rx, ry, rz, straight_wrist
from .lunges import plant
from .olympic import jerk_stance
from .shoulders import lockout, rack


def turn_bell(f, s, turn, contact):
    """Use the outside of the forearm as the bearing surface in the rack."""
    if contact:
        along = (f.pose.head(f"forearm{s}") - f.grip(s)).normalized()
        outside = (s * X - along * (s * along.x)).normalized()
        resting = along * 0.641 + outside * 0.768
        current = turn @ -Z
        correction = current.rotation_difference(current.lerp(resting, contact))
        turn = correction.to_matrix() @ turn
    f.swivel(s, "kettlebell", turn)


def double_jerk(rig, t, *, split=False):
    p, lift = jerk_stance(rig, t, split, lower=True)
    p.elevate(17 * lift)
    f = Frame(p)
    for s in SIDES:
        rack(p, s, lift, neutral=True, bell=True)
        lockout(p, s, lift)
        turn_bell(f, s, ry(-s * 55) @ rx(6 + 14 * lift) @ rz(s * 78), 1)
    return f


def clean(rig, t, *, one=False, press=False, snatch=False, dead=False, split=False, db=False):
    # Non-press reps reverse into the same backswing. Presses keep a distinct
    # rack pause between the clean, the press and the controlled return.
    if press:
        u = rep(t, 0.028, 0.321, 0.693, 0.968)
        extension = rep(t, 0.357, 0.488, 0.527, 0.665)
    elif split:
        u = rep(t, 0.04, 0.408, 0.681, 0.984)
        extension = ease((u - 0.569) / 0.394)
    elif db and snatch:
        u = ease((t - 0.047) / 0.752)
        extension = ease((u - 0.542) / 0.389)
    else:
        u = rep(t, 0.029, 0.478, 0.544, 0.969)
        extension = ease((u - 0.59) / 0.389) if snatch else 0
    p = Pose(rig)
    f = Frame(p)
    width = 0.232 if one else 0.157 if db else 0.294 if dead else 0.352
    floor_start = db and snatch
    hanging = db and not snatch
    swing = not db and not dead
    pitch = 57 if swing else 66 if db else 61
    low = 0.459 if floor_start else 0.587 if swing else 0.642 if one else 0.677
    if hanging:
        low = 0.75
    hike = rep(u, 0.027, 0.214, 0.245, 0.497) if swing else 0
    drive = ease((u - (0.245 if swing else 0.116)) / (0.302 if swing else 0.406))
    if hanging:
        drive = 1 - rep(u, 0.023, 0.207, 0.228, 0.501)
    loaded = 1 - drive
    catch = rep(u, 0.582, 0.815, 0.858, 1) if not split else rep(t, 0.257, 0.383, 0.467, 0.68)
    kick = rep(u, 0.389, 0.522, 0.543, 0.657)
    front = rear = 0
    if split:
        front = rep(t, 0.268, 0.383, 0.49, 0.579)
        rear = rep(t, 0.268, 0.383, 0.579, 0.696)
    height = lerp(0.899, low, loaded) + 0.058 * kick + 0.192 * hike
    height -= (0.15 if split else 0.093 if snatch else 0.066) * catch
    lean = 1.5 + (pitch - 1.5) * loaded + 6 * hike + 6 * catch
    trunk_lean(p, lean, gaze=0.23)
    back = (0.249 if swing else 0.281) * loaded + 0.049 * catch - 0.05 * kick
    p.hips((0, back, height))
    feet = {}
    for s in SIDES:
        step = front if s > 0 else rear
        toe = 29 * kick + (39 * rear if s < 0 else 0)
        yaw = 4 if db else 25 if swing and not one else 14 - 12 * step
        foot = Foot(rig, s, width - 0.093 * step, yaw)
        feet[s] = foot.place((-0.34 if s == 1 else 0.461) * step, 0.069 * math.sin(math.pi * step), toe)
    outward = 1.33 if swing and not one else 0.2 if db else 0.41
    plant(p, feet, {s: (s * outward, -1, 0) for s in SIDES})
    p.elevate(9 * kick + 17 * extension)
    if one:
        p.delta["scapula-1"] = p.delta["spine"].copy()
        relaxed(p, -1, rx(18 * loaded + 26 * hike), spread=22 + 23 * hike)
    turn = ease((u - 0.459) / 0.444)
    near = ease((u - 0.297) / 0.353)
    for s in (1,) if one else SIDES:
        shoulder = p.head(f"arm{s}")
        width_grip = 0.012 if one else 0.296 if db else 0.121
        # Establish the first pull from the actual implement height. During
        # the hike, the upper arm travels back as the bell passes the hips.
        first = Vector((s * width_grip, -0.458 if swing else -0.081, 0.076 if floor_start else 0.303))
        if hanging:
            first = shoulder + Vector((s * 0.062, -0.046, -0.655))
        else:
            first = first.lerp(Vector((s * width_grip, 0.175, 0.586)), hike)
            first.z += (0.725 if floor_start else 0.502) * drive
            if not swing:
                first.y -= (0.248 if split else 0.211) * ease((u - 0.19) / 0.238)
        middle = shoulder + Vector((s * (-0.028 if one else 0.014), -0.374, -0.313))
        racked = shoulder + Vector((s * 0.021, -0.188, 0.046))
        if snatch:
            racked.y -= 0.06
        grip = first.lerp(middle, near).lerp(racked, turn)
        grip.y -= 0.061 * math.sin(turn * math.pi)
        grip = grip.lerp(shoulder + Z * 0.679 - Y * 0.012, extension)
        grip.y -= 0.058 * math.sin(extension * math.pi)
        span = grip - shoulder
        if span.length > 0.677:
            grip = shoulder + span.normalized() * 0.677
        pole = Vector((s * 0.441, 1, 0.044)).lerp(Vector((s * (1.18 if snatch else 0.63), 0.166, -1)), near)
        pole = pole.lerp(Vector((s * 0.425, -0.802, -1)), turn)
        pole = pole.lerp(Vector((s * 0.701, -0.865, -0.21)), extension)
        straight_wrist(p, s, grip, pole, -s * X, forearm_roll=s * (44 + 6 * extension))
        lockout(p, s, extension)
        if db:
            # A neutral wrist keeps both heads clear of the thigh.
            f.swivel(s, "dumbbell", rz(s * lerp(90, 16, extension)))
        else:
            # Guide the ball outside the forearm as the hand penetrates the
            # handle, keeping the mass below the hand through the rack.
            roll = ease((u - 0.409) / 0.407)
            roll_angle = 55 * roll + 18 * math.sin(roll * math.pi)
            swing_angle = 56 * hike - 36 * rep(u, 0.295, 0.505, 0.561, 0.79) + 6 * roll + 14 * extension
            turn_bell(f, s, ry(-s * roll_angle) @ rx(swing_angle) @ rz(s * 78 * roll),
                      ease((u - 0.51) / 0.157))
    return f


add("double kettlebell jerk", double_jerk, frames=64, az=41, el=13)
add("double kettlebell split jerk", double_jerk, split=True, frames=85, az=48, el=13)
for name, options, frames, camera in [
    ("double kettlebell clean", {}, 66, 49),
    ("double kettlebell clean and press", dict(press=True), 96, 36),
    ("double kettlebell dead clean", dict(dead=True), 68, 49),
    ("double kettlebell swing snatch", dict(snatch=True), 76, 49),
    ("double kettlebell dead split snatch", dict(dead=True, snatch=True, split=True), 99, 51),
    ("kettlebell swing clean", dict(one=True), 69, 47),
    ("single arm clean and press", dict(one=True, press=True, dead=True), 94, 36),
    ("dumbbell clean and press", dict(press=True, db=True), 97, 39),
    ("dumbbell snatch", dict(db=True, snatch=True, one=True), 55, 43),
]:
    add(name, clean, frames=frames, side=1 if name in ("single arm clean and press", "dumbbell snatch") else None,
        bilateral=["glutes"] if name == "dumbbell snatch" else (),
        loop=name != "dumbbell snatch", az=camera, el=14,
        variant="kettlebell" if name == "single arm clean and press" else None, **options)
