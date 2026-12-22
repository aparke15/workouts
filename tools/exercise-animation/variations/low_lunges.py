"""Kneeling hip stretches with a fixed knee, and an active lunge rotation."""
from mathutils import Vector
from pose import Pose, ease, rep
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .inversions import sole_at
from .leg_mobility import hands_on_hips
from .tabletop import kneel, palm
from .warriors import rise_arms


def floor_lunge(rig, advance, pitch, *, rear=0.3, front=-0.413, wide=0.143, heel=0, couch=False):
    p = Pose(rig)
    p.turn(rx(pitch))
    kneel(p, -1)
    p.delta["thigh-1"] = rx(advance + 3.2) @ ry(4)
    p.place("thigh-1", p.rest("shin-1"), (-0.137, rear, 0.061))
    if couch:
        p.delta["shin-1"] = rx(146)
        p.delta["foot-1"] = rx(204) @ rz(9.17)
    knee = (0.095, -1, 0.14) if wide < 0.3 else (0.616, -1, 0.22)
    ankle = Vector((wide, front, -sole_at(heel).z))
    if heel:
        ankle.y += 0.081 - sole_at(heel).y
    p.leg(1, ankle, knee, rx(heel) @ rz(-9.17 if wide < 0.3 else 9))
    p.bend("head", rx(-0.278 * pitch))
    return p


def kneeling(rig, t, *, mode):
    d = stroke(t, mode != "rock")
    low, couch = mode == "low", mode == "couch"
    advance = 37 + 18 * d if low else 8 + 8 * d if couch else 1 + (19 if mode == "rock" else 24) * d
    pitch = 69 - 69 * d if low else 29 - 29 * d if couch else 2
    p = floor_lunge(rig, advance, pitch, front=-0.452 if low else -0.241 if couch else -0.197, couch=couch)
    if low:
        rise_arms(p, d)
        lift = ease(d / 0.563)
        for s in SIDES:
            start = Vector((s * 0.252, -0.518, 0.032))
            wrist = start.lerp(p.head(f"hand{s}"), lift)
            sh = p.head(f"arm{s}")
            if (wrist - sh).length > 0.599:
                wrist = sh + (wrist - sh).normalized() * 0.599
            direction = (-Y).lerp(p.delta[f"hand{s}"] @ -Z, lift)
            inside = (-Z).lerp(-s * X, lift)
            p.hold(s, None, direction, inside, (s, -0.396, -0.844), wrist=wrist, forearm_roll=40 * s)
        return Frame(p, hands=SIDES)
    f = hands_on_hips(p)
    if couch:
        f.bench((0, 0.710, 0), yaw=90)
    return f


def half_split(rig, t):
    d = stroke(t)
    p = floor_lunge(rig, 56 - 57 * d, 59 + 22 * d, front=-0.536, heel=-47 * d)
    for s in SIDES:
        sh = p.head(f"arm{s}")
        wrist = Vector((s * 0.223 + 0.074, sh.y - 0.066, 0.186))
        p.hold(s, None, -Z, -s * X, (0.471 * s, 1, 0.224), wrist=wrist, forearm_roll=s * 43)
    return Frame(p, hands=SIDES)


def lizard(rig, t):
    d = stroke(t, True)
    p = floor_lunge(rig, 34 + 29 * d, 71 + 6 * d, front=-0.488, wide=0.369)
    for s in SIDES:
        palm(p, s, (-0.082 + 0.214 * s, -0.563, 0.032), (0.412 * s, 1, 0.015),
             yaw=5 * s, forearm_roll=s * 55)
    return Frame(p, hands=SIDES)


def turn(rig, t):
    dip = rep(t, 0.04, 0.241, 0.317, 0.505)
    reach = rep(t, 0.385, 0.663, 0.758, 0.976)
    p = Pose(rig)
    p.turn(rx(72 + 12 * dip + 12 * reach))
    p.hips((0, -0.118, 0.427 - 0.139 * dip + 0.039 * reach))
    p.bend("spine", ry(-69 * reach))
    p.bend("head", rx(-13))
    p.leg(1, (0.369, -0.512, 0.09), (0.635, -1, 0.571), rz(9))
    ankle = Vector((-0.135, 0.671, -sole_at(72).z))
    turn = rx(72) @ rz(9.17)
    p.leg(-1, ankle, (-0.152, -1, -0.429), turn)
    palm(p, -1, (-0.232, -0.541, 0.032), (-0.224, 1, -0.175), yaw=-6, forearm_roll=-55)
    # Drop to the inside elbow, then unwind the upper arm to vertical.
    base = Vector((0.136, -0.527, 0.032))
    sh = p.head("arm1")
    down = base - Y * (0.2 * dip)
    axis = ry(-179 * reach) @ -Z
    wrist = down.lerp(sh + axis * 0.598, ease(reach / 0.275))
    hand = ry(-179 * reach) @ rx(-90 * (1 - ease(reach / 0.39)))
    wrist.z = max(wrist.z, 0.032 + 0.183 * max(0, (hand @ Z).z))
    p.hold(1, None, hand @ -Z, hand @ Y, (0.65, 0.897, -0.834 * dip), wrist=wrist, forearm_roll=55)
    return Frame(p, hands=SIDES)


for name, mode, az in [
    ("half-kneeling hip flexor rock", "rock", 114),
    ("kneeling hip flexor stretch", "stretch", 51),
    ("low lunge", "low", 55),
    ("bench couch stretch", "couch", 72),
]:
    add(name, kneeling, mode=mode, side=1 if mode == "low" else -1,
        loop=mode == "rock", frames=82, az=az, el=12)
add("low lunge to half split", half_split, side=1, frames=99, az=113, el=17)
add("lizard stretch", lizard, loop=False, frames=80, az=42, el=22)
add("world's greatest stretch", turn, frames=117, az=44, el=18)
