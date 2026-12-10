# phase 29: implementation plan

How to build [phase 29](phase-29-muscle-heatmap.md). Merged from two independent plans (Claude
Sonnet 5.5 and GPT-6.1 Sol), checked against the code at `9acb2e1`. Where this and the spec
disagree, this wins.

## decisions (spec's open questions)
1. **Last trained: not in this phase.** The "hard day" rule says triceps weren't trained after a
   4-set bench press (the spec's own example 5). Reusing the shades would also make dark mean both
   "a lot" and "recent". File an issue: days since the last counted set, no threshold, as text in the
   list. So no `musclesOfLog` extraction, toggle, recency code or recency glossary terms.
2. **Weighting:** keep main = 1, others = ½. File the stretches-count-as-glutes problem (158
   glutes-first entries) as a library issue.
3. **Bands:** absolute. 4. **Clients overview:** no.
5. **Figure:** one, neutral, for now. The owner wants a male / female / neutral choice later: a
   setting, and a second and third set of control points in `scripts/body-art.ts`.
6. **Week:** calendar week, as the list.
7. **"Sets":** whatever `muscleWeek` counts. It already leaves out warm-ups (`stats.ts:260`).

## what the spec gets wrong
| spec | code | do |
|---|---|---|
| the list is the full fallback | it only has muscles with sets, and `Empty` replaces it when there are none (`Progress.tsx:180`) | add buttons for the zero-set muscles |
| cardio needs no message | cardio sets count in `m.sets`, so a treadmill-only week says "the library doesn't know what these exercises work yet" | fix the message (PR 1) |
| `pointer-events="stroke fill"` | not a valid value | `stroke` and `fill` on separate hit paths |
| picked row gets `bg-raised` | 1.07–1.21:1 on `panel`, so invisible | `ring-2 ring-ink` |
| legend "1–3", "4–9" | sets move in halves | `0` · `½–3½` · `4–9½` · `10+` |
| `line` outline ≥ 1.5:1 on `panel` | 15 of 26 themes fail (wheat 1.25) | see contrast |
| light themes may fail the bands | none do | no accent changes |
| paths go in the progress tab's chunk | there isn't one (`App.tsx:14` imports it eagerly) | leave it eager: about 6 KB on a 687 KB entry |
| e2e logs bench and back squat together | the template has `dumbbell back squat` on strength a and `bench press` on strength b (`src/db/templates.ts:51`, `:69`) | see tests |
| trainer check in `trainer.spec.ts` | no logged sets there | `sync.spec.ts:91` already opens a client's progress with a synced squat set |

## design
**`src/domain/bodyMap.ts`** (pure; not `heatmap.ts`, a word the glossary will say to avoid)
```ts
export type Drawn = Exclude<Muscle, 'cardio'>;
export const DRAWN: readonly Drawn[];                    // MUSCLES order
export type Band = 0 | 1 | 2 | 3;
export const BAND_STARTS = [4, 10] as const;
export const BAND_OPACITY = [0, 0.35, 0.65, 1] as const;
export const BAND_LABELS = ['0', '½–3½', '4–9½', '10+'] as const;
export interface Heat { muscle: Drawn; sets: number; band: Band; exercises: readonly string[] }
export function setBand(sets: number): Band;
export function heatOf(week: MuscleWeek): Heat[];        // DRAWN order, zeros included; never recounts logs
export function emptyReason(week: MuscleWeek): 'none' | 'cardio' | 'unknown' | undefined;
export function bodySummary(week: MuscleWeek, when: string): string;                     // aria-label
export function readout(week: MuscleWeek, picked: Drawn | null, when: string): string;
```
- The wording lives here because vitest has no DOM. `muscleWeek` and `MuscleWeek` don't change:
  no muscles + sets > 0 + no unknown sets means cardio only.
- "most" in the readout and summary comes from `week.muscles[0]`, so ties sort as the list does.

**State.** `Muscles` (`Progress.tsx:152`) owns `pick: { start: number; muscle: Drawn } | null`, and it
counts only while `pick.start === start`. Stepping weeks, or the week rolling over with the app open,
clears it with no effect. One `toggle(muscle)` serves the figure, the rows and the chips. All four
(fills, readout, rows, label) derive from the one `m` per render.

**`src/ui/components/BodyMap.tsx`** is controlled: `{ heat, picked, onPick, label }`.
- Figures only inside `role="img"`, shapes `aria-hidden`. Legend and readout go outside it, since
  `role="img"` hides its children. Readout: `aria-live="polite"`, `min-h-6`.
- One click handler per figure; `data-pick` says which muscle was tapped. Two invisible layers above
  the shapes: every shape's 10px stroke (about 5px reach), largest first so the smallest wins a near
  miss, then every shape's own area, so a tap inside a muscle is never its neighbour's.
- `vector-effect="non-scaling-stroke"` on every stroke. No `<defs>` ids: phase 30 may render it twice.
- Picked: a last, untappable layer with a 4px `panel` halo under a 2px `ink` stroke on every shape
  of the muscle. `ink` on `hit` alone is only 1.27:1 in navy.
- A tap on the svg outside any `[data-muscle]` clears. Use `click`, not pointerdown, so scrolling works.
- `forced-color-adjust: none` on the svg.

**List.** Rows become `<li><button aria-pressed>`, full width, ≥ 44px, with the count in the
accessible name. Under them a "no sets" group has one chip button per zero-set muscle, shown on empty
weeks too. Tiles keep using `MuscleWeek`, so zeros don't inflate "muscles". Add "warm-ups don't count"
to the footnote.

## contrast
Measured with `theme.ts`'s `mix` and `contrast`.
- **Bands pass in all 26 themes.** Worst, all wheat: band 3 on 0 is 3.32 (floor 3), neighbours 1.42
  (floor 1.3).
- **Outlines: change no theme tokens.** `line` is used for borders all over the app. Instead:
  - body outline and **band 0** shapes: `dim` at `stroke-opacity .5`, ≥ 2.07:1 on `panel`.
  - **bands 1–3**: a `panel` gap, ≥ 1.56:1 against the shade.
  - Don't use the `dim` stroke on shaded shapes. It drops to 1.02–1.3:1 on bands 2–3 in many themes,
    so two strong neighbours (quads and adductors) would merge.
- **Custom themes:** ones derived from the built-ins pass. The editor also accepts accents at 3:1 on
  the base, which give as little as 2.20 (band 3 on 0) and 1.27 (neighbours). Don't tighten the
  editor. Test the derived ones at full floors, and `#ffffff/#949494`, `#000000/#5a5a5a` and
  `#1a1a1a/#666666` (base/accent) at 2 and 1.2.

## artwork
The main risk: a figure that looks wrong undoes the phase.
- **All the spec's regions are drawn**, plus front and side delts as separate shapes (both
  `shoulders` for now) and an unshaded shin. The small ones are hard to tap on the full figure, so
  the list has a close-up of each muscle (`MuscleCloseUp`, a crop of the same shapes).
- **Source:** `scripts/body-art.ts` holds one control polygon per shape on the 100×200 grid, one side
  only. It writes `src/ui/bodyPaths.ts`: `SHAPES`, each `{ id, view, muscle, pair, at, d }`, where `at`
  is a point inside the shape, and the unshaded `BODY`, `HEAD` and `SHIN`. Regions come from the artwork, so there is no `REGIONS` table in the domain.
- **Encoding:** closed quadratic B-splines, `M m0 Q p1 m1 Q p2 m2 … Z`, 1 decimal. Double a control
  point for a sharp corner.
- **Symmetry:** a `pair` is mirrored at render with `matrix(-1 0 0 1 100 0)`. Only the traps, body and
  head are drawn across the middle.
- **Check by eye:** `--sheet` renders the app's own `BodyMap` to a PNG, at 150×300 and double
  resolution: midnight, paper, wheat and daylight × no sets, a push day, mixed, everything. `--debug`
  draws one large figure with ids, tap points and tap areas. Edit, render, look, repeat until it reads
  as a person at 150px, seams are even, and the small shapes can be tapped.

## PR 1: the figure, read-only
1. `bodyMap.ts` + tests; the cardio-only message in `Progress.tsx`.
2. `body-art.ts`, `bodyPaths.ts`. **Stop here and show the owner the contact sheet.**
3. `BodyMap.tsx` (captions, legend, label), placed between the tiles and the list, and a close-up
   in each list row.

Tests:
- `setBand` at 0, 0.5, 3.5, 4, 9.5, 10, 40. `heatOf` on worked examples 1–4, with zeros, order and
  warm-ups left out. Every `emptyReason`. Summary wording.
- `theme.test.ts`: bands and outlines as above.
- `bodyPaths.test.ts`: every `Drawn` muscle has a shape, path grammar, inside the viewBox, `at` inside
  its shape, pairs stay on their side, paint order by size, ≤ 6,500 bytes of path data.
- `BodyMap.test.ts`: every shape painted in its band's shade on both sides, one labelled image, no
  color literals, close-ups in frame.
- `e2e/sync.spec.ts`, after line 92: the trainer sees `quads` at band 1 in the client's space.

## PR 2: pick and read
Pick state, row buttons, chips, readout, picked layer, and `GLOSSARY.md` (muscle group, main muscle,
body map, band; leave out the spec's "_Avoid_: muscle (in code)", since the code says `Muscle`).

`e2e/body-map.spec.ts`, 390×844:
- From the template, log 3 sets of dumbbell back squat: quads and glutes band 1, chest band 0.
- Tap a quad → "quads · 3 sets · dumbbell back squat" and its row is pressed. Tap the row → cleared.
- Pick hamstrings on the figure → "hamstrings · 0 sets" and its chip is pressed. Same by keyboard.
- Tap outside the body → cleared. ‹ → all band 0, pick cleared.
- Switch to paper and back → same bands.
- Tap with `page.mouse` at the shape's `at` (`data-at`): `locator.click()` aims at the box's centre,
  which can be outside a bent shape.

By hand before merging: taps and scrolling on a real iPhone, and the label in VoiceOver. Neither has
been tested.

Afterwards: file the two issues above.

## later: finer muscle groups
Not in this phase: groups are fixed in `library.ts`, `library_clean` in `schema.sql` and the importer,
and stored on shared library entries. Compared with another app's 22 groups, all 16 of ours match one
of theirs. What ours lump together, and how many of the 708 rows in our main source list could fill a
split (as a primary / secondary muscle):

| theirs | ours | rows |
|---|---|---|
| front, side, rear delts | shoulders | 69/123, 37/20, 16/60 |
| upper traps | upper back | 34/112 (all of the trapezius) |
| serratus | chest | 0/60 |
| tibialis | none | 1/4 |
| neck | none | no column for it |

Worth doing: the three delts, then traps. Not worth it: tibialis and neck.

Done in #85: the three delts and the traps are their own groups.
