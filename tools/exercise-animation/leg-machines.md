# Leg machines

The five canonical names and primary highlights come from the [curated catalog](../../src/domain/library.ts).
The [how-tos](../../src/data/howtos/howtos.json) set the starting positions, direction and pauses.
Each 72-sample loop shows one working rep. Setup adjustments and unracking happen before the loop.

## Review points

- **Leg press** uses a 45° sled. The feet share one translating carriage, with two tread plates to
  keep the space between the legs visible. Check the side view for the soft finish and the rear
  three-quarter view for heel contact. [PureGym's angled press guide](https://www.puregym.com/exercises/legs/quad-exercises/leg-presses/45-degree-leg-press/)
  informed stance, trunk support and sled direction.
- **Leg extension** and **leg curl** use the same knee pivot. The roller bears on the front of the
  shins for extension and on the lower calves for the seated curl. The curl has a fixed second roller
  over the thighs and a retracted cushion. See the [Cybex VR1 knee machine manual, exercise section](https://kb.cybexintl.com/Owners_Manuals/Strength/cybex-13265-vr1-leg-extension-leg-curl-manual-english-data.pdf#page=15).
- **Abduction machine** starts narrow with pads outside the knees. **Adduction machine** starts wide
  with the pads inside. The backs of the inner pads meet at the squeeze. Each footrest follows its
  own leg. See the [Cybex VR1 hip machine manual](https://kb.cybexintl.com/Owners_Manuals/Strength/cybex-13180-vr1-hip-abduction-adduction-manual-english-data.pdf#page=15)
  and [Life Fitness Insignia setup instructions](https://kb.cybexintl.com/Owners_Manuals/Strength/Life_Fitness_Insignia_Series_Owners_Manual_9481201_Rev_BE.pdf#page=24).

The station dimensions, pad offsets and joint ranges fit this mannequin. The simplified machines
omit resistance stacks and adjustment hardware. All geometry and motion are original.

## Verification

After the [standard export](README.md#shared-rig-webgl-prototype), run
`node check-leg-machines.mjs` from this directory. It checks the published tracks against the
published skeleton at every sample and halfway between samples. Inspect WebGL at 0%, 25%, 50%
and 75% in both themes, including a drag to the side with the knee pivot. Trainer signoff and
physical device validation are pending.
