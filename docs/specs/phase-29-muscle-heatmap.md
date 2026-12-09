# phase 29: muscle heatmap

## goal
Show at a glance what this week's training hit: a front and back body outline with each muscle
group shaded by its sets, beside the "muscles" list the progress tab already has. The numbers
stay the same. Only the way of reading them is new. Optionally, a second view shades each
muscle by how long ago it was last trained properly, as long as we can label it honestly (see
open question 1).

What exists today (phase 9): `muscleWeek` (`src/domain/stats.ts:247`) counts sets per muscle
for one week. A set counts in full for the exercise's main muscle (`entry.muscles[0]`) and as
half for each other muscle it lists. Cardio is skipped, and exercises the library doesn't know
are counted under "unknown". The `Muscles` section (`src/ui/screens/Progress.tsx:150`) shows
that as three tiles and a bar list, with ‹ › to step back up to 12 weeks. The heatmap is a
second way to draw that same `MuscleWeek`.

## scope
in:
- `src/domain/heatmap.ts` (new, pure): muscle → diagram regions, set count → shade band,
  and "last trained" per muscle for the recency view.
- `BodyMap` (new SVG component, hand-drawn in-house): front and back figures side by side,
  regions filled by band using theme tokens only, tap a region to read it.
- progress tab: the diagram sits at the top of the existing `Muscles` section, follows the
  same ‹ › week, and highlights the matching row of the list. The list stays as the text
  equivalent and is always shown.
- the same section in a trainer's view of a client space (it's the same screen, so this comes
  for free).
- a "this week · last trained" `Segmented` toggle, **only if open question 1 is answered
  yes**. Otherwise slice 3 is dropped.
- a contrast test of the shade bands across all 26 built-in themes, plus the custom-theme
  rule.

out (non-goals):
- new muscles or finer regions (front/side/rear delts, upper/lower chest, traps apart from
  upper back). The 16 groups in `MUSCLES` (`src/domain/library.ts:13`) are fixed by the server
  and the shared library. Splitting them is a library change, not a heatmap change.
- "readiness", "recovered" or "fatigued" verdicts, recovery percentages, or suggestions of
  what to train today (Fitbod-style). That's adaptive generation, which the plan lists under
  "possible in the future".
- a heatmap on the clients overview cards (open question 4), or a "neglected muscle" flag.
- a per-exercise "what this works" diagram on `ExerciseProgress` and in the library picker.
  This is a cheap follow-up once `BodyMap` exists (see suggested slices), not part of the
  phase.
- body shape, sex or skin-tone variants of the figure. There is one neutral outline.
- filtering by program type (a separate leftover in the plan, "sets-per-muscle could filter
  by program type"). The heatmap inherits it if that lands.
- storing anything. Everything is computed on the phone from records that already exist.

## user stories
- as a lifter, I open progress and see which parts of my body got work this week without
  reading 14 rows.
- as a lifter, I tap the dark-looking hamstrings on the back view and read "hamstrings · 0
  sets this week". Then I know what to add on Friday.
- as a lifter, I step back a week with ‹ and the figure and the list both change together.
- as a trainer, I open a client's space, go to progress, and see that the client's program
  has skipped the back of the body for three weeks.
- as a VoiceOver user, I get the same information from the list, and the figure doesn't get in
  the way: one summary label, not 30 unlabelled shapes.
- (if open question 1 is yes) as a lifter, I switch to "last trained" and see that my chest
  was last trained 2 days ago and my calves 11 days ago.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`hit`, `raised`, `line`, `dim`,
`panel`) so the 26 themes, high contrast and custom themes all keep working.

**progress tab, `Muscles` section** (`Progress.tsx:150`)
- Order: heading row with ‹ week › (unchanged), the three tiles (unchanged), then **the
  figure**, then the bar list (unchanged), then the footnote (unchanged).
- The figure is a card (`rounded-2xl border border-line bg-panel p-4`), with front and back
  figures side by side, each ~150×300 CSS px at 390px (the card's inner width is ~326px). They
  have captions "front" and "back" in `text-xs text-dim`. On wide screens the figure is capped
  at 360px wide and centered.
- A readout line above the figures, like the charts' `Readout` (`Chart.tsx:56`):
  - nothing picked: "most: quads · 9 sets" (from `m.muscles[0]`), or "no sets this week yet".
  - a region picked: "hamstrings · 4.5 sets · romanian deadlift, leg curl". Exercises come
    from `MuscleWeek.muscles[].exercises` and are truncated with an ellipsis.
- Tap a region to pick it. The region gets a 2px `ink` outline, and the matching `<li>` in the
  list gets `bg-raised`. Tap the same region or empty space to clear the pick. Tapping a row in
  the list picks the region too (both ways). The pick resets when the week changes.
- Small regions (forearms, calves, obliques, abductors) are below 44px. Each region's hit
  area is its path plus an invisible 10px stroke (`stroke="transparent"`,
  `pointer-events="stroke fill"`). Where hit areas overlap, the smaller region wins (it's drawn
  last). The list is the full fallback, so no muscle can only be reached by tapping the figure.
- A legend under the figures: four swatches labelled "0", "1–3", "4–9", "10+" sets (the bands
  below), in `text-xs text-dim`. Swatches are 16×16 with a `line` border, so the "0" swatch
  still shows on the panel.
- A muscle with no sets is drawn in the body color (`raised`) with a `line` outline, the same as
  "0" in the legend. Cardio has no region: when `cardio` would have sets, the readout's
  nothing-picked line adds " · cardio not shown". **But** `muscleWeek` already drops cardio, so
  today this never shows. The text is listed here only so it isn't forgotten if that changes.
- Unknown exercises: no change. The existing footnote already says "n sets not counted…".
- Empty week (`m.sets === 0`): the figure is still drawn, all in the body color, so the
  section doesn't jump in height when you step through weeks. Then comes the existing
  `Empty` message.
- Animation: none. A changed week swaps fills instantly. This respects reduced motion
  without a special case.

**"last trained" view** (slice 3, only if open question 1 is answered yes)
- A `Segmented` under the heading row: "sets · last trained", local state, default "sets".
  The ‹ › week stepper is hidden in "last trained" mode, because it is always "as of now".
- Bands, by days since the muscle last got **a hard day** (definition below): "today", "1–2
  days", "3–6 days", "7+ days / never". Fill: the most recent band is the strongest, using the
  same four shades as the sets view, so no new colors are needed.
- The readout says "chest · last trained Tue (2 days ago) · bench press". The list in this mode
  is sorted by last trained (most recent first), and each row says "2 days ago" instead of
  showing a bar.
- A fixed caption under the legend, not dismissible: "when you last trained each muscle, from
  your logged sets. it doesn't know how you slept or how hard it felt, so it can't tell you
  you're recovered." (Wording to be settled in open question 1.)

**trainer viewing a client's space**
- `ProgressScreen` already renders the shown space's records (`loadStatsInput`), so the
  trainer sees the client's figure with no extra work. The readout's wording doesn't change ("4
  sets", not "they did 4 sets"), matching the rest of the progress tab.

**clients overview** (`src/ui/screens/Clients.tsx`): unchanged in this phase (open question 4).

## shade bands
Fixed, absolute bands (not relative to the week's top muscle), so this week and last week can
be compared by eye, and a light week looks light:

| band | sets (main = 1, others = ½) | fill |
|------|-----------------------------|------|
| 0 | 0 | `raised` (body color) |
| 1 | > 0 and < 4 | `hit` at opacity `0.35` over `raised` |
| 2 | ≥ 4 and < 10 | `hit` at opacity `0.65` over `raised` |
| 3 | ≥ 10 | `hit` at opacity `1` |

- The 10 matches the common "about 10+ hard sets per muscle per week" rule of thumb. The
  legend shows set counts only, never "optimal" or "too little" (open question 3).
- Opacity rather than `color-mix()`: `fill="var(--color-hit)" fill-opacity="…"` over a
  `raised` base path works on every Safari the app supports, and needs no new token.
- Colour is never the only cue. The readout, the list and the legend carry the numbers, and the
  picked outline uses `ink` (≥ 4.5:1 on `panel` in every theme, already tested).

## mapping catalog muscles to regions
`MUSCLES` has 17 values. 16 are drawn, and `cardio` is not. One muscle can have several
regions (left and right, front and back). Every muscle shows on at least one view.

| muscle | front view regions | back view regions |
|--------|--------------------|-------------------|
| chest | `chest-l`, `chest-r` | |
| shoulders | `delt-front-l/r` | `delt-rear-l/r` |
| biceps | `biceps-l/r` | |
| triceps | | `triceps-l/r` |
| forearms | `forearm-front-l/r` | `forearm-back-l/r` |
| upper back | `traps-front-l/r` (the trapezius above the collarbone) | `traps-l/r`, `rhomboids` |
| lats | | `lats-l/r` |
| lower back | | `erectors` |
| abs | `abs` | |
| obliques | `obliques-l/r` | |
| glutes | | `glutes-l/r` |
| quads | `quads-l/r` | |
| hamstrings | | `hamstrings-l/r` |
| adductors | `adductors-l/r` (inner thigh) | `adductors-back-l/r` (small, inner thigh from behind) |
| abductors | `abductors-l/r` (outer hip, beside the quads) | `abductors-back-l/r` (glute medius, above glutes) |
| calves | `calves-front-l/r` (the inner edge of the calf seen from the front) | `calves-l/r` |
| cardio | — | — |

- Unshaded shapes with no muscle (head, hands, feet, knees, neck, shins) are drawn in `raised`
  at reduced opacity, cannot be tapped, and are `aria-hidden`.
- The mapping lives in the domain as data, so a test can check it covers every muscle:
  `REGIONS: Record<Exclude<Muscle, 'cardio'>, { front: RegionId[]; back: RegionId[] }>`.
  It's typed against `Muscle`, so adding a muscle to `MUSCLES` breaks the build until it's
  mapped.
- **Catalog quality matters more on a figure than in a list.** The imported catalog
  (`src/data/exercises/exercises.json`, 707 entries) maps anatomical words onto our groups in
  `scripts/import-exercises.ts:63` (`MUSCLE_WORDS`). Two consequences are visible on the
  figure:
  - "serratus anterior" → chest, "rhomboids"/"levator scapulae"/"traps" → upper back,
    "brachialis" → biceps. The regions are drawn to match those choices: `rhomboids` is part of
    upper back, and there is no separate serratus.
  - 158 of the 707 imported entries list `glutes` first (often stretches and mobility moves,
    e.g. "90/90 hold"), so mobility work lights up glutes at full weight. That's the existing
    counting rule (phase 9), not new, but the figure makes it obvious. Open question 2.

## primary vs secondary
- The library has one ordered list per exercise: "main ones first" (`library.ts:84`, and the
  importer's `muscles`/`secondary` columns are merged into one list,
  `import-exercises.ts:206`). The app uses only "first = main". The boundary between primary
  and secondary in the source CSV is lost on import.
- This phase **keeps the existing rule** (`muscles[0]` = 1 set, others = ½), so the figure, the
  tiles and the list always agree. One function (`muscleWeek`) is the only place that rule
  lives.
- Known distortions, listed rather than fixed:
  - compound lifts with two real primaries (back squat: quads 1, glutes ½, adductors ½, lower
    back ½) undercount the second one.
  - exercises whose first muscle is `cardio` (19 imported entries, 26 in grid-view, e.g.
    "incline treadmill walk") give their other muscles ½ each and no full set to anything.
    A 30-minute walk logged as one set lights glutes, quads and calves faintly. That is
    arguably right.
  - up to 6 muscles per entry (`LIBRARY_LIMITS.muscles`), each at ½, so an odd catalog entry
    (e.g. "kettlebell overhead carry", 6 muscles) shades a lot of the body.
- A richer model (a `primaryCount` on `LibraryEntry`, or keeping the importer's split) is
  open question 2. It touches the shared library's server schema (`library_submit`) and the
  admin review, so it's a library phase of its own.

## data model
None. No new record kind, no new fields, no Dexie version bump, no migration, no sync change, no
`schema.sql` change, no export format change. The heatmap is a pure function of
`StatsInput` (already loaded by `loadStatsInput`, `src/db/stats.ts:13`, with deleted programs'
training already removed by `liveTraining`) and the merged library (`useLibrary`).

The view toggle ("sets · last trained") is component state, not a setting. If people ask for it
to stick, it would become an account setting next to "workout view" (phase 7), which is a
privacy-policy line ("your settings: … ") and a one-field `account_records` change. It's not
planned here.

## domain logic
`src/domain/heatmap.ts` (new, pure)
```ts
import { MUSCLES, type Muscle } from './library';
import type { MuscleWeek } from './stats';

export type Drawn = Exclude<Muscle, 'cardio'>;
export type View = 'front' | 'back';
export type RegionId = string; // ids from the artwork, e.g. 'quads-l'; see the table above
export const REGIONS: Record<Drawn, Record<View, readonly RegionId[]>>;
export const DRAWN: readonly Drawn[]; // MUSCLES without 'cardio', in MUSCLES order

export type Band = 0 | 1 | 2 | 3;
export const SET_BANDS = [4, 10] as const;       // band 1 below 4, band 2 below 10, band 3 at/above
export const BAND_OPACITY = [0, 0.35, 0.65, 1] as const;
export function setBand(sets: number): Band;     // 0 → 0; (0,4) → 1; [4,10) → 2; ≥10 → 3

/** Each drawn muscle's sets and band for one week, including 0s, in DRAWN order. */
export function heatOf(m: MuscleWeek): { muscle: Drawn; sets: number; band: Band; exercises: string[] }[];

/** Which muscle a region belongs to (for taps). */
export function muscleOfRegion(id: RegionId): Drawn | undefined;
```

"last trained" (slice 3, only if open question 1 is yes)
```ts
/** A day the muscle got at least HARD_DAY_SETS sets, counted the muscleWeek way (main 1, others ½). */
export const HARD_DAY_SETS = 3;
export interface LastTrained { muscle: Drawn; day?: number /* local midnight */; exercises: string[] }
export function lastTrained(input: Pick<StatsInput, 'logs' | 'exercises'>, find: (name: string) => LibraryEntry | undefined, now: number, lookbackDays = 28): LastTrained[];
export type RecencyBand = 0 | 1 | 2 | 3; // 3 today, 2 1–2 days, 1 3–6 days, 0 7+ / never
export function recencyBand(day: number | undefined, now: number): RecencyBand;
```
- To share the counting with `muscleWeek`, extract its per-log loop into
  `musclesOfLog(log, exercises, find): { muscle: Muscle; weight: 1 | 0.5 }[] | 'unknown' | undefined`
  in `stats.ts`. `muscleWeek` keeps its signature and behavior (its tests pin that), and
  `lastTrained` buckets by local day instead of by week.
- "Hard day" = ≥ 3 weighted sets on one calendar day, so one warm-up-ish set of curls doesn't
  reset biceps to "today". If phase 21's `SetLog.rpe` exists on a set, it still counts as 1 or
  ½. RPE is not used to weigh sets here (open question 1). If phase 25 (set types) lands,
  warm-up sets are excluded in `musclesOfLog`, and so from both views at once.
- Days are local calendar days (same as `weekStart`, `stats.ts:195`), so "today" flips at
  midnight, not 24 hours after the set.

worked examples (library entries as in `CURATED`):
1. This week: back squat 3 sets, romanian deadlift 3 sets, bench press 4 sets. `muscleWeek` →
   quads 3, glutes 1.5 + (RDL's share), chest 4, … `heatOf`: chest band 2 (4 ≥ 4), quads band 1
   (3 < 4), triceps band 1 (bench's ½ × 4 = 2). Calves band 0 and are drawn in the body color.
2. 10 sets of lat pulldown → lats 10 → band 3. Biceps get ½ × 10 = 5 → band 2. Regions:
   `lats-l/r` on the back view and `biceps-l/r` on the front.
3. "plank" logged 3 times, `abs` first → abs 3 → band 1, obliques if listed ½ × 3 = 1.5 → band 1.
4. Only "my weird machine" (not in the library): every region is in the body color. The tiles
   say "sets 4", and the footnote explains the 4 uncounted sets, as today.
5. Recency: Mon bench 4 sets (chest 4 → hard day), Wed 2 sets of push-ups (chest 2, not a hard
   day). On Thu, chest is "last trained Mon (3 days ago)", band 1. Triceps: Mon ½ × 4 = 2 + Wed 1
   = no single day ≥ 3 → "not in the last 4 weeks" if nothing else. That's a fair criticism of
   the rule and a reason for open question 1.
6. A deleted program's sets: already gone from `loadStatsInput` (phase 16). Restoring it brings
   them back on the figure.
7. A quick swap (phase 20) logs on the replacement exercise, so the replacement's muscles
   count, which is what was actually done.

## the artwork
- **Drawn in-house**, in the style of the app's other charts (`src/ui/components/Chart.tsx`:
  "no chart library, so the app stays light and the CSP needs nothing"). It's a simple,
  stylized, gender-neutral outline made of flat regions with 1px `line` gaps between them. It
  is not anatomical illustration, and it has no shading, gradients, faces, nipples or
  underwear lines.
- Two `<svg viewBox="0 0 100 200">` figures. Each region is one `<path>` with
  `data-region="quads-l"`, symmetric left and right (draw one side, mirror with
  `transform="scale(-1,1)"` in the data so the shipped paths are explicit).
- Where it lives: path data in `src/ui/bodyPaths.ts` (plain `Record<RegionId, string>`,
  hand-tuned, rounded to 1 decimal place). The component is in
  `src/ui/components/BodyMap.tsx`. Budget: ≤ 6 KB minified for the paths, checked by a
  unit test on the module's string length. It is part of the progress tab's chunk, not the
  main entry.
- **If artwork is sourced instead of drawn**: only CC0 or MIT/ISC/BSD licensed SVG, verified
  from the license file in the source repository (not a README claim), with the license text
  added to a `THIRD_PARTY_NOTICES` file and the source URL in `bodyPaths.ts`'s header. No
  CC-BY-SA (share-alike would cover the app's own code in some readings), no "free for
  personal use", and no stock illustrations. Its region boundaries must still be reworked to
  the table above, so sourcing saves less than it seems. **Recommendation: draw our own.**
- RTL and mirrored layouts: not relevant (the app is English-only). "Left" on the front view
  is the figure's right. Region ids use the figure's own side (`-l` = the figure's left).

## theming and contrast
- Fills and strokes use only CSS variables: body `var(--color-raised)`, gaps and outlines
  `var(--color-line)`, shade `var(--color-hit)` + `fill-opacity`, picked outline
  `var(--color-ink)`, non-muscle parts `var(--color-raised)` at `opacity .6`. There are no
  literal colors in `BodyMap.tsx` (a unit test greps for `#` in the file, like other
  token-only checks).
- The figure sits on `panel`. These need to be distinguishable in **every** theme:
  - band 3 (`hit`) against band 0 (`raised`): ≥ 3:1 (WCAG 1.4.11 non-text contrast).
  - each band against the next: ≥ 1.3:1, so neighbouring bands can be told apart by eye.
    Picked as a floor for "visibly different shade", not a WCAG figure, because the numbers
    are always available as text.
  - `raised` body against `panel` background: the silhouette must read as a shape. Not every
    theme gets 1.3:1 here (e.g. midnight `#262626` on `#171717` is ~1.2:1), so the outline in
    `line` carries the shape. `line` vs `panel` is checked at ≥ 1.5:1.
- `src/domain/theme.test.ts` gains a "heatmap bands" case. For each of the 26 built-in themes
  (tokens read the way the existing tests do) and for `customTokens` of a few sample custom
  themes, it computes each band's color as `mix(raised, hit, BAND_OPACITY[b])` (`mix` from
  `theme.ts:63`, the same blend the browser does for an opaque underlay) and asserts the
  ratios above.
- If a theme fails: the fix is per theme in `src/index.css` (a stronger `hit` on light themes
  is the likely one). Do not special-case the figure. Expected trouble spots, to check first:
  light themes with dark accents (paper `#15803d` over `#f4f4f5`-ish raised is fine at full
  strength, but band 1 at 0.35 may be under 1.3:1 from band 0), and espresso/walnut/cocoa
  (yellow-green accent on warm grey).
- Custom themes: `checkCustomTheme` already requires accent ≥ 3:1 on base. Band 3 against
  `raised` can come out slightly lower. No new check is added to the custom theme editor. The
  readout and list cover it. This is noted in the editor's existing help text only if testing
  shows it matters.
- High contrast theme (`contrast`, cyan accent on black): passes easily. In forced-colors
  mode (Windows high-contrast, rare on this app's phones), SVG fills are overridden, so add
  `forced-color-adjust: none` on the svg so the shades survive, since the outline already
  uses `ink`.

## accessibility
- The `<svg>` pair is one `role="img"` group with an `aria-label` that summarizes:
  "body map, this week: most sets quads 9, then chest 6, hamstrings 4.5; 8 muscles not
  trained". Up to the top three, then the count of zeros. The regions are `aria-hidden` (no
  30 unlabelled focus stops).
- **The text equivalent is the existing list** (`<ul>` of `<li aria-label="quads: 9 sets">`,
  `Progress.tsx:184`), which stays on screen in every mode. In "last trained" mode its rows
  read "chest: last trained 2 days ago".
- Region taps are a pointer convenience. Keyboard and switch users pick via the list rows,
  which become `<button>`s (they're `<li>`s today, `Progress.tsx:185`) with `aria-pressed`
  when picked. The readout is `aria-live="polite"`, like the week label is today.
- Dynamic type: the figure scales with the card's width, not font size. Legend and readout
  text use the normal text classes, so they grow.
- Reduced motion: there is no motion.

## where it shows
- **progress tab** (personal spaces, client spaces seen as the client, and a trainer's view of
  a client's space): yes, in the `Muscles` section.
- **trainer's own space** (where they write programs): its progress tab shows the trainer's
  own logged sets, as today.
- **clients overview**: no, in this phase. The overview reads all client spaces at once
  (`ClientRecords`, `src/domain/clients.ts:41`, which has `exercises` and the training logs),
  so a 48px thumbnail per card is technically cheap. But a card already carries name, last
  trained, a four-week strip and flags, and a thumbnail that small isn't readable. Open
  question 4.
- **workout recap / finished workout screen**: no (phase 30 "recaps" may reuse `BodyMap`).

## edge cases
- **No library match for any exercise**: the figure is all body color, and the footnote
  explains it. That's expected for trainers who write free-text names. "Add to library"
  (phase 9 contribution) is the fix, and the readout links nowhere new.
- **Shared library entry still pending review** (`SharedEntry.status: 'pending'`, `mine`):
  `findInLibrary` already uses it on the phone that submitted it, so that phone shades it and
  another phone in the same space might not until it's approved. This is the same as the list
  today. Note it in the trainer docs, don't fix it.
- **Half sets**: 4.5 sets is band 2 (≥ 4). Readout and list use `fmtNum` ("4.5 sets"), as
  today.
- **Week boundary**: weeks start Sunday, local time (`weekStart`). A trainer in another time
  zone sees the client's sets bucketed by the trainer's phone's time zone, as the existing list
  does. This is not new.
- **Very old weeks**: ‹ stops at 12 weeks back (`WEEKS`), as today.
- **Per side exercises** (phase 15): one logged set is one set (per side doesn't double it).
  This is unchanged.
- **Supersets, intervals and timers**: each logged set is counted by its exercise's library
  entry. Interval timers as exercises (phase 13) are usually unknown to the library and so
  uncounted.
- **Skipped sets**: `done: false` isn't counted (`muscleWeek` filters `!l.done`).
- **Edited set logs**: `latestPerPlan` already keeps one log per plan.
- **Many muscles at band 3**: fine. That's a big week, and the figure is mostly filled.
- **Region overlap at 390px**: abductors on the front view sit between quads and obliques.
  The smallest regions are drawn last so they win taps, and the 10px hit stroke doesn't extend
  past the figure outline.
- **Landscape and desktop** (trainers on desktop, plan "usually on desktop"): the card caps at
  360px wide. In the wide layout, the figure and list could sit side by side (`md:` grid), but
  that's optional polish.

## files to touch
- `src/domain/heatmap.ts` (+ `heatmap.test.ts`): regions, bands, `heatOf`,
  `muscleOfRegion`; slice 3 adds `lastTrained`, `recencyBand`.
- `src/domain/stats.ts` (+ test): extract `musclesOfLog` from `muscleWeek` (no behavior change).
  This is only needed for slice 3.
- `src/ui/bodyPaths.ts`: hand-drawn path data, front and back.
- `src/ui/components/BodyMap.tsx`: the figure, legend and readout. Taps call `onPick(muscle)`.
- `src/ui/screens/Progress.tsx`: render `BodyMap` in `Muscles`, shared pick state, list rows
  as buttons; slice 3 adds the toggle and the recency list.
- `src/domain/theme.test.ts`: band contrast across built-in and sample custom themes.
- `src/index.css`: only if a theme fails the band test (per-theme `--color-hit` tweak, which
  must still pass the existing theme tests).
- `e2e/heatmap.spec.ts`: new.
- `GLOSSARY.md`: the terms below (by whoever implements the phase, not by this spec).
- No change to `supabase/schema.sql`, `src/domain/kinds.ts`, `src/db/*`, `src/sync/*` or
  `src/legal/privacy.html` (see privacy).

## tests
unit (vitest):
- heatmap: `REGIONS` covers every muscle in `MUSCLES` but `cardio`, every muscle has ≥ 1
  region, region ids are unique across muscles, and every id in `REGIONS` exists in
  `bodyPaths.ts` (and every tappable path in `bodyPaths.ts` is in `REGIONS`).
- `setBand`: 0 → 0, 0.5 → 1, 3.5 → 1, 4 → 2, 9.5 → 2, 10 → 3, 40 → 3.
- `heatOf`: includes zero muscles, keeps `exercises`, excludes cardio, and matches
  `muscleWeek`'s numbers exactly for the worked examples 1–4.
- `muscleOfRegion`: left and right, front and back map back to the same muscle; unknown ids →
  `undefined`.
- stats: `muscleWeek`'s existing tests pass unchanged after the `musclesOfLog` extraction.
- (slice 3) `lastTrained`: worked example 5; the hard-day threshold at exactly 3; local-day
  boundaries (a set at 23:59 and one at 00:01 are different days, using a fixed `TZ` in the
  test as other date tests do); lookback cut-off; deleted-program sets absent;
  `recencyBand` edges (0, 1, 2, 3, 6, 7 days, undefined).
- theme: band contrast as described, for all 26 built-in themes and 3 sample custom themes
  (one light, one dark, one mid-grey base).
- size: `bodyPaths.ts` export total string length ≤ 6000.

e2e (playwright, 390×844):
- `heatmap.spec.ts`: start from a template, log 4 sets of bench press and 3 of back squat (on
  library names). On progress, the figure is visible. The `chest` front regions have the band-2
  fill-opacity and `quads` have band 1 (asserted via `data-band` on the path, not pixel
  colors). Tap the left quad → readout "quads · 3 sets · back squat", and the quads list row is
  pressed. Tap the quads row → same pick. ‹ to last week → all regions `data-band="0"`, readout
  "no sets last week yet". Switch theme to "paper" in settings, come back, and the figure is
  still there with the same `data-band`s (smoke for token use).
- Accessibility: the `role="img"` label mentions "chest 4" and "quads 3". The list rows are
  buttons with `aria-pressed`.
- Trainer: in `trainer.spec.ts`'s fixture, open a client's space → progress → the figure shows
  the client's sets (one assertion, no new fixture).
- (slice 3) toggle to "last trained" with `page.clock` fixed: chest "today", others "not in the
  last 4 weeks". The week stepper is hidden.

## privacy & security
- Nothing new is stored or synced. The figure is computed on the phone from set logs and the
  exercise library, which are already covered by the privacy policy ("the weights, reps, rounds
  and times you log", and the shared library's muscles). **No privacy policy change** for
  slices 1–2.
- Who sees it: exactly who already sees the sets. A trainer viewing a client's space sees the
  client's figure, as they already see the client's list.
- Slice 3 ("last trained") also stores nothing. If open question 1 ends up using phase 23's
  check-in soreness, that data is account-level and shared per trainer only when the client
  opts in (phase 23). Then the recency view must use it only for the account's own figure, or
  for a trainer who has that share. It must not leak into the client-space progress tab a
  trainer sees without it. That rule would go in the spec of whatever phase adds it.
- Threats: the figure reads only validated records (`isValidRecord` on pull and import) and
  the library (fixed muscle list, checked by `parseSharedEntry`, `library.ts:235`). Path data
  is static, in-repo code. No user text is placed in the SVG except via React text nodes in the
  readout (escaped). The CSP doesn't change (inline SVG elements, no `style` attribute
  strings beyond React's, no external images).

## glossary (proposed terms; add to `GLOSSARY.md` when the phase is implemented)
- **Muscle group**: one of the fixed values in `MUSCLES` (`src/domain/library.ts`). The
  library tags each exercise with up to six, main first. `cardio` is a muscle group in the
  data but not drawn on the body map. _Avoid_: muscle (in code), body part.
- **Main muscle**: the first muscle group of a library entry. A set counts in full for it and
  as half for the others. _Avoid_: primary, target.
- **Body map**: the front and back figure on the progress tab, shaded by sets per muscle group
  for one week. _Avoid_: heatmap (in UI copy), muscle chart.
- **Band**: one of four shade levels on the body map (0, 1–3, 4–9, 10+ sets).
- **Hard day** (only if slice 3 ships): a calendar day with at least 3 sets for a muscle
  group, counted main = 1, others = ½.
- **Last trained** (only if slice 3 ships): the most recent hard day for a muscle group.
  _Avoid_: recovery, readiness, fresh.

## open questions
1. **Is a "recovery" view honest without sleep and effort data?** The app knows which sets were
   logged and when. RPE exists only if phase 21 ships and the trainer turns it on per exercise.
   Sleep and soreness exist only as weekly 1–5 check-ins (phase 23), on the account, opt-in to
   share. Apps that show "recovered 80%" model that from far more (or just guess). Options:
   (a) no recency view at all; (b) **recommended:** a plain "last trained" view, named and
   captioned as days-since, with no percentages and no "ready" or "recovered" language, as
   specced in slice 3; (c) a modelled "recovery %" using RPE and check-in soreness when
   present. (c) is a guess dressed as a measurement, edges toward the "adaptive generation"
   item the plan parks, and would need privacy rules for check-in data in a trainer's view.
   **Recommend (b), or (a) if the owner thinks even days-since invites misreading.**
2. **Fix primary/secondary in the library?** Today only `muscles[0]` counts in full. Options:
   keep it (recommended for this phase: the figure and list must agree, and the rule is
   simple to explain in the footnote); add `LibraryEntry.mainCount` (1–3) so squats count quads
   *and* glutes in full, which needs an importer change, a curated pass over `CURATED`, a
   `library_submit`/`library_review` schema field, and admin review UI; or a separate
   "mobility/stretch" category so stretches don't light up glutes. **Recommend keeping it now
   and filing the mobility/stretch problem (158 glutes-first imported entries) as a library
   cleanup issue**, because it affects the existing list too.
3. **Absolute bands or relative to the week's top muscle?** Relative always shows a "hot" muscle
   even in a two-set week, which flatters light weeks and makes weeks incomparable.
   **Recommend absolute (0 / 1–3 / 4–9 / 10+)**, with set counts in the legend and no
   "target" language. If the owner wants targets ("10–20 sets for growth"), that's a goal
   feature per muscle, not part of the heatmap.
4. **A body map on the clients overview?** A per-card 48px thumbnail isn't readable, and the
   card is busy. A larger figure behind a tap on the card duplicates the client's progress tab,
   which the trainer can already open. A text flag ("no back-of-body work in 2 weeks") would be
   new logic with false positives (a program that's intentionally upper-only). **Recommend
   no** for this phase. Revisit together with phase 23's flags if trainers ask.
5. **One neutral figure, or a choice of figures?** Other apps offer male and female outlines.
   That adds artwork, a setting (and its privacy line), and nothing to the data. **Recommend one
   neutral outline.**
6. **Week window: calendar week (Sun–Sat, as the list does) or a rolling 7 days?** Rolling 7
   days avoids a blank figure on Sunday morning, but then the figure and the list would
   disagree unless both change. **Recommend calendar week** to match the list and the other
   weekly numbers (`weeklySummary`). Revisit with any "week starts Monday" setting.
7. **Should "sets" become "hard sets" when phases 21, 25 or 31 land?** Phase 25 (set types)
   should exclude warm-up sets from `muscleWeek`, and the figure follows for free. Phase 31
   (volume trends) may define "hard sets" (e.g. RPE ≥ 7, or not a warm-up). **Recommend the
   figure always uses whatever `muscleWeek` counts**, and that phase 31 owns that definition.

## suggested slices
1. **body map, read-only**: `heatmap.ts` (regions, bands, `heatOf`), `bodyPaths.ts`,
   `BodyMap.tsx` with legend and summary label, placed in `Muscles`. Theme band test, path
   coverage and size tests. No taps yet. Ships value alone.
2. **pick and read**: region taps and the readout, list rows as buttons with `aria-pressed`,
   two-way pick, `heatmap.spec.ts`, GLOSSARY terms (body map, band, main muscle, muscle group).
3. **last trained** (only if open question 1 is (b)): `musclesOfLog` extraction,
   `lastTrained`/`recencyBand`, the toggle, recency list rows, caption, tests, and the
   "hard day" and "last trained" glossary terms.
4. (follow-up, not this phase) **what an exercise works**: a small static `BodyMap` on
   `ExerciseProgress` and in the library picker's entry details, with the main muscle at band 3
   and the others at band 1. Reuses everything above with no new logic.
