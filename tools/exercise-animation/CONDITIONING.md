# Conditioning demos

The eight movements use the CURATED keys in [library.ts](../../src/domain/library.ts)
and the matching instructions in [howtos.json](../../src/data/howtos/howtos.json).
Only jump rope (calves), rowing machine (upper back) and stair climber (glutes)
have drawable supporting regions. The other five keep the normal contour lines
without highlighting a region. Trainer and physical-device review are pending.

## Motion and contacts

- The two jumping jack landings share a forefoot pivot. High knees and level
  treadmill running use opposite-arm drives. During support the runner travels
  at belt speed. The run shows the steady stride, omitting startup and stopping.
- The skipping rope is a single continuous loop of motion. A shaped cord and
  two grips turn together about a horizontal axis. The hands follow small
  circles. Check the underfoot pass at 0% and the overhead pass at 50%.
  The taut curve does not simulate slack or floor bounce.
- The seated bike uses opposing cranks with level pedals. The elliptical uses
  oval, level platforms with opposite moving handles. Check both at 25% and 75%.
- The row starts at the catch. The seat leads, the trunk opens, then the
  handle reaches the lower ribs at sample 18 of 54. On recovery the hands
  clear the knees before the seat returns. The chain pays out along a level
  line. The closed hands and single trunk joint limit wrist and spine detail.
- The stepmill descends by two treads per cycle. Each shoe rides its step
  through weight transfer. Check toe clearance and both rail grips from the
  side and rear as the other foot comes through.

## Equipment

`exercises/conditioning.py` keys the ordinary 20 Hz body tracks. Pedals, the
rowing seat and the rowing grip use v2 joint attachments. A single joint
cannot also turn the rope, cycle stairs or extend a chain independently.
`conditioning_props.py` builds those mechanisms as unskinned glTF scenes.
Repeated nodes share quantized meshes. The one optional clip uses named-node
translation, rotation and scale with LINEAR interpolation (SLERP for rotations).
The viewer clones the scene per attachment and samples the clip after the
body channels. Only equipment nodes scale. The skeleton and track format stay
unchanged. Equivalent treads and belt marks exchange places across the seam.

Re-export with the pinned environment as in the [README](README.md). Check
the full rep from both sides of the seam, including seek to 100% and resume.
Small between-sample contact errors can occur with 50 ms skeletal interpolation.
Measure each distinct prop once with Node's default `gzipSync` as in the rig test.

## Motion references

These informed technique and timing only. All geometry and motion are original.

- [Peloton on jumping jacks and high knees](https://www.onepeloton.com/blog/lower-body-strength)
  and [running under the hips](https://www.onepeloton.com/en-GB/blog/overstriding)
- [Crossrope on wrist position and low jumps](https://www.crossrope.com/blogs/blog/how-to-jump-rope)
- [Peloton on cycling form](https://www.onepeloton.com/en-GB/blog/correct-cycling-form)
- [Concept2 rowing technique](https://www.concept2.com/training/rowing-technique)
  and [foot straps](https://www.concept2.com/blog/the-necessity-of-foot-straps)
- [StairMaster stepmills](https://reseller.corehandf.com/category/Stepmills)
  and [Gold’s Gym on climbing form](https://www.goldsgym.com/blog/how-to-incorporate-the-stair-climber-workout-into-your-routine/)
- [Hospital for Special Surgery on elliptical technique](https://www.hss.edu/health-library/move-better/elliptical-benefits)
  and [Hofmann et al. on elliptical linkages](https://www.asep.org/asep/asep/JEPonlineOCTOBER2013_Hofmann.pdf#page=3)
