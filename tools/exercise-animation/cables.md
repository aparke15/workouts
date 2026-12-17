# Cable and shoulder demos

The seven movements use the primary muscle lists in [the curated catalog](../../src/domain/library.ts)
and the variants in [the written how-tos](../../src/data/howtos/howtos.json).
The row and pushdown share a straight bar. The raise and reverse fly use a pair
of dumbbells. The overhead extension uses one.

## Cable sockets

In [cables_props.py](cables_props.py), the origin of each pulley, bar and rope
grip is its line connection. Preserve these node names and origins when editing
the hardware. The v2 track places the pulley on the station and carries the
handle or grips with the hands. After joint interpolation,
[the viewer helper](../../src/ui/exerciseCable.ts) draws the line between the
sockets. The two rope grips mirror each other across the pulley plane. Their
spacing determines where the two 38 cm branches meet the wire. The
[regression test](../../src/ui/exerciseCable.test.ts) checks the connections
at each key and halfway between keys.

## Form references for trainer review

- Face pull uses [NASM's eye-height setup](https://www.nasm.org/resource-center/exercise-library/face-pull)
  and [Jeff Cavaliere's grip and finish cues](https://learn.athleanx.com/articles/shoulders-for-men/stop-doing-face-pulls-like-this).
  Check the split and the hands rotating back beside the ears.
- Kneeling cable crunch follows [PhysioPrint's stationary hip position](https://www.physioprint.org/en/exercise/kneeling-cable-crunch).
  The pelvis stays over the knees. The single spine joint and head share the curl.
- Overhead extension follows [ACE's upper-arm positioning](https://www.acefitness.org/resources/everyone/exercise-library/74/triceps-extension/)
  and [Brad Borland's two-hand grip](https://www.muscleandstrength.com/node/1211).
  The mannequin's rigid fists approximate palms supporting the upper plate.
