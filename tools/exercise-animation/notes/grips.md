# Shrugs, hangs, curls and raises

The 16 movements below use the setups and variants in the
[exercise guides](../../../src/data/howtos/howtos.json). Distances describe
the shared mannequin. They are for checking animation and equipment contact.

| Exercises | What to look for |
| --- | --- |
| Dumbbell, kettlebell, barbell and behind-the-back barbell shrugs | Both shoulder blades rise and pause together. The loads travel vertically, the elbows stay long and the head stays still. Check the gap between the bar and thighs from the side. |
| Scapular pull ups and dead hang | Both hands stay on the bar 58 cm apart. The scapular pull raises the body about 6 cm without bending the elbows. The dead hang starts on the edge of the bench, clears it, settles and stops. |
| Barbell curl, close-grip barbell curl and seated dumbbell curl | The upper arms hold still. Both palms turn up as the load rises. The two bars use grip widths of 48 cm and 36 cm. The seated model rests on the pad with both shoes planted. |
| Reverse curl and dumbbell reverse curl | Check the overhand grip at the midpoint of each arc. Distribute the rotation through the forearm so the upper arm and its outlines stay still. |
| Single-arm hammer curl | The wrist stays neutral. The loaded side carries the highlight and the opposite arm stays still. |
| Bodyweight and seated dumbbell lateral raises | Both arms sweep out to the sides. Check the path from above the shoulders, then orbit behind to check where each arm meets the trunk. |
| Dumbbell and barbell front raises | Both hands travel forward to shoulder height. Watch the space between the load and thighs at the bottom and the constant grip width on the way up. |

## Reviewing the model

- The upper and lower portions of each trapezius share the library's
  `traps` highlight. In muscle view, rotate from the collar over the
  shoulder to the nape, then check the two borders beside the spine.
  Compare with the shrug at its highest point. The shoulder should rise
  without pulling the lower ribs or folding the base of the neck.
- For the crossed-arm front squat, look up from just below the bar
  at full depth. The chest and abdominal contours should stay
  separate. Both fists rest against the bar and the elbows remain above it.
  The back squat loads the upper traps.
- The rig has fixed fingers. Check the wrist angle as well as the distance
  from each palm to the handle. The grip tests sample halfway between keys,
  including the closing interval on loops.

From the repository root, run the following after exporting the tracks.

```sh
pnpm exec vitest run src/domain/exerciseRigGrips.test.ts src/domain/exerciseRigCore.test.ts src/ui/exerciseContacts.test.ts src/ui/exerciseEquipment.test.ts src/ui/exerciseContours.test.ts
```

Compare the shoulder and outer forearm contours with the attachment points
described in [Anatomy and actions of the trapezius muscle](https://pubmed.ncbi.nlm.nih.gov/23916077/)
and [Forearm brachioradialis muscle](https://pubmed.ncbi.nlm.nih.gov/30252366/).
All paths come from the app's own body drawing.
