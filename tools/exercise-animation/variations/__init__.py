"""Movement families for the imported exercise guides."""

from dataclasses import dataclass
from pathlib import Path
import json


@dataclass
class Movement:
    name: str
    sample: object
    options: dict
    frames: int
    loop: bool
    muscles: list
    side: int | None
    bilateral: list
    azimuth: int | None
    elevation: int | None
    variant: str | None
    focus: str | None
    until: float | None
    dwell: int
    preview: float | None

    def poses(self, rig):
        # A hold plays the authored setup and stops on the working pose. The
        # rest of the cycle, where the lifter comes back out, is not sampled.
        last = self.frames if self.until is None else round(self.frames * self.until)
        for index in range(last + self.dwell + (0 if self.loop else 1)):
            yield self.sample(rig, min(index, last) / self.frames, **self.options)


ROOT = Path(__file__).resolve().parents[3]
SOURCES = ROOT / "src/data/exercises"
GUIDES = json.loads((ROOT / "src/data/howtos/howtos.json").read_text("utf-8"))["howtos"]
# Imported sources in reverse precedence (see src/domain/catalog.ts).
ENTRIES = {entry["name"]: entry for filename in ("plyometrics", "grid-view", "exercises")
           for entry in json.loads((SOURCES / f"{filename}.json").read_text("utf-8"))["exercises"]}
MOVES = {}


def add(name, sample, *, frames=72, loop=True, active=None, side=None, bilateral=(),
        az=None, el=None, variant=None, focus=None, until=None, dwell=0, preview=None, **options):
    """Require an explicit pose function and options for each guide.

    `until` is the phase of the working pose for a timed hold whose sampler also
    returns to the start. `dwell` adds still samples there if the pose is only
    reached briefly. `preview` is the position shown before playback when a
    movement that plays once ends somewhere other than its key pose.
    """
    if until is not None:
        assert 0 < until <= 1, name
        loop = False
    assert dwell == 0 or until is not None, name
    assert preview is None or (not loop and 0 < preview < 1), name
    assert name in GUIDES and name not in MOVES, name
    # The viewer reflects the angle for a left-side demonstration.
    assert az is None or 0 < az < 180, (name, az)
    assert el is None or 0 < el < 45, (name, el)
    entry = ENTRIES[name]
    muscles = entry["muscles"]
    drawable = [m for m in muscles if m not in ("cardio", "shoulders")]
    if active is None:
        main = muscles[:entry.get("mains", 1)]
        active = [m for m in main if m in drawable] or drawable[:1]
    assert set(active) <= set(drawable) and bool(active) == bool(drawable), name
    assert not bilateral or (side and set(bilateral) < set(active)), name
    MOVES[name] = Movement(name, sample, options, frames, loop, sorted(active), side,
                           sorted(bilateral), az, el, variant, focus, until, dwell, preview)


def catalog():
    from . import arms, presses, shoulders, raises, carries, cardio
    from . import squats, lunges, unilateral, steps, jumps, agility
    from . import deadlifts, hinges, olympic, ballistics, stations, calves, standing_legs, bridges
    from . import thrusts, side_lying, tabletop, pushups, power_push, planks, rollouts, inversions
    from . import pullups, hangs, dips, turnovers, climbs, supports, rows, bench_rows, cable_rows
    from . import pulldowns, suspension, side_support, reverse, leg_core, crunches, folds
    from . import core_equipment, standing_core, throws, getup, upper_stretches, shoulder_mobility
    from . import leg_mobility, balances, forward_folds, warriors, low_lunges, crossed, kneeling
    from . import floor_mobility, pilates_side, prone, dogs, dog_flows, hip_switch, seated_hips
    from . import seated_folds, band_stretches, supine_stretches, wall_rest, overhead_rolls
    from . import plyo_jumps, plyo_bounds, plyo_boxes, plyo_push, plyo_throws, plyo_partner, plyo_strikes
    return MOVES
