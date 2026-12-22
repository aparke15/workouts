"""A sampled pose, rigid GLB attachments, and flexible station hardware."""

from dataclasses import dataclass
from mathutils import Matrix, Vector

from pose import IDENTITY, rotation, transform

SIDES = (-1, 1)
X = Vector((1, 0, 0))
Y = Vector((0, 1, 0))
Z = Vector((0, 0, 1))


@dataclass
class Pin:
    """A world position, optionally carried by a bone (even between samples)."""
    position: Vector
    joint: str | None = None


def pin(point):
    return point if isinstance(point, Pin) else Pin(Vector(point))


class Frame:
    def __init__(self, pose, attachments=(), *, hands=()):
        self.pose = pose
        self.open_hands = tuple(hands)
        self.attachments = list(attachments)
        self.swivels = set()
        self.parts = []

    def grip(self, side):
        joint = f"hand{side}"
        return self.pose.point(joint, self.pose.grip(side))

    def handle(self, side):
        return Pin(self.grip(side), f"hand{side}")

    def item(self, name, position, turn=IDENTITY, joint=None):
        world = transform(turn, position)
        self.attachments.append((name, joint, self.pose.placement(joint, world) if joint else world))

    def weight(self, side, name="dumbbell", turn=IDENTITY):
        """Mount a weight in hand space. The grip centre stays on the shaft."""
        joint = f"hand{side}"
        self.attachments.append((name, joint, transform(turn, self.pose.grip(side))))

    def swivel(self, side, name, turn):
        """Let a rigid load turn in a closed hand without releasing its grip."""
        self.swivels.add(len(self.attachments))
        self.item(name, self.grip(side), turn, f"hand{side}")

    def bar(self, center=None, turn=IDENTITY):
        if center is None:
            center = (self.grip(1) + self.grip(-1)) / 2
        self.item("barbell", center, turn, "hand1")

    def tube(self, start, end, radius=0.017, finish="steel"):
        self.parts.append(dict(shape="tube", a=pin(start), b=pin(end), radius=radius, finish=finish))

    def cord(self, points, radius=0.019, finish="rope"):
        self.tube(points[0], points[-1], radius, finish)
        self.parts[-1]["via"] = [pin(p) for p in points[1:-1]]

    def box(self, center, size, finish="pad", turn=IDENTITY):
        self.parts.append(dict(shape="box", a=pin(center), size=size, finish=finish, turn=turn))

    def ball(self, center, radius, finish="ball", turn=IDENTITY, shape="ball"):
        size = (radius,) * 3 if isinstance(radius, (float, int)) else radius
        self.parts.append(dict(shape=shape, a=pin(center), size=size, finish=finish, turn=turn))

    def disc(self, center, radius, thickness, finish="rubber", axis=X):
        edge = Vector(axis).normalized() * (thickness / 2)
        self.tube(Vector(center) - edge, Vector(center) + edge, radius, finish)

    def bench(self, center=(0, 0, 0), yaw=0):
        self.item("bench", center, rotation("Z", yaw))

    def post(self, base, height, width=0.055, finish="frame"):
        self.box(Vector(base) + Z * (height / 2), (width, width, height), finish)

    def rail(self, x, y, height=2.1, length=0.68):
        self.box((x, y, 0.023), (0.095, length, 0.046), "steel")
        self.post((x, y, 0.04), height - 0.04)
        self.box((x, y, height), (0.078, 0.085, 0.045), "rubber")

    def ez_bar(self, center, angle=0, width=0.245):
        """The two angled grip sections straddle the hand centres."""
        center = Vector(center)
        cross = rotation("X", angle) @ Y
        self.tube(center - X * 0.075, center + X * 0.075, 0.015, "chrome")
        for s in SIDES:
            grip = center + s * width * X
            a, b = grip - s * 0.071 * X - cross * 0.031, grip + s * 0.071 * X + cross * 0.031
            self.tube(center + X * (s * 0.075), a, 0.015, "chrome")
            self.tube(a, b, 0.016, "steel")
            self.tube(b, center + X * (s * 0.42), 0.015, "chrome")
            self.tube(center + X * (s * 0.42), center + X * (s * 0.61), 0.023, "chrome")
            self.disc(center + X * (s * 0.49), 0.137, 0.063)
            self.disc(center + X * (s * 0.525), 0.049, 0.009, "steel")
