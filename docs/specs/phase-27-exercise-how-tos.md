# phase 27: exercise how-tos

## goal
Answer "how do I do this one?" without leaving the app. Every exercise in the built-in catalog
gets a short how-to: how to set up, the movement in a few steps, two to four cues, the common
mistakes, and the muscles it works. It shows where an exercise is chosen (the library picker),
where it's read (the exercise page) and where it's done (the logger), one tap away and never in
the way of logging a set. Exercises people add to the shared library can carry a how-to too,
checked by an admin like the rest of the entry. The trainer's own cues (phase 17) stay first:
the how-to is the generic version, the trainer's notes are this lifter's version.

This closes the smaller leftover "a short how-to per exercise in the catalog (phase 9)" in
`workouts-plan.md`, and decides the other catalog leftover (`exercise-dataset.json`).

## scope
in:
- one how-to per built-in catalog entry (64 hand-written in `CURATED`, `src/domain/library.ts`,
  plus the imported entries from `src/domain/catalog.ts`; ~740 in all), written in our own words,
  shipped as app data in a lazily loaded chunk that is still precached for offline.
- shape: setup, steps, cues, mistakes (all short text lists); muscles come from the library
  entry (`LibraryEntry.muscles`), not duplicated.
- shown in: the name field's match line and the swap sheet (`src/ui/components/LibraryPicker.tsx`,
  `src/ui/swap.tsx`), the exercise page (`ExerciseDetail.tsx`) and the exercise's progress page
  (`ExerciseProgress` in `Progress.tsx`), and the logger (`Logger.tsx`), collapsed under the
  trainer's notes.
- alias lookup: "rdl" shows the romanian deadlift how-to (same lookup as `findInLibrary`).
- the trainer's exercise form gets "use the how-to's cues" to start `Exercise.notes` from them.
- shared library: an optional how-to on a suggestion (`library_submit`), edited and approved by
  an admin in `LibraryReview.tsx` (`library_review`), shown to everyone once approved.
- a coverage script that lists catalog entries without a how-to, and a test that every how-to
  belongs to a catalog entry.
- one media option (see "media" below); **recommended: text plus an outbound "find a demo" link**,
  final call is open question 1.
- decide `src/data/exercises/exercise-dataset.json`: **recommended: delete it** (open question 4).

out (non-goals):
- videos hosted or embedded by the app ("exercise videos" is a stated non-goal in
  `workouts-plan.md`, "non-goals"). Form checks of the lifter's own video are phase 38.
- how-tos on exercises that exist only in a program (free-text names not in the library): the
  trainer's `Exercise.notes` covers those.
- a trainer writing their own private how-to per exercise across programs (a "my library"):
  `Exercise.notes` per program stays the only trainer text. Copying a program copies the notes.
- translations; the catalog is English only.
- editing the how-to of an already approved shared entry (admins can reject and re-add; a
  `library_edit` RPC is a later slice if it's asked for).
- anything generated at runtime (no AI-written how-tos on the phone or the server).
- images/diagrams in v1 unless open question 1 picks them.

## user stories
- as a lifter on a new program, I see "bulgarian split squat" in the logger, tap "how to", read
  four lines, and close it; my next set is still one ✓ away.
- as a lifter picking an exercise for my own program, I type "face pull", see "how to ›" under the
  match, and check it's the one I mean before adding it.
- as a lifter swapping a busy machine, the swap sheet's suggestions each open their how-to, so I
  pick one I know how to do.
- as a trainer, my cues ("elbows at 45°, pause on the chest") show above the generic how-to, so
  the client reads mine first.
- as a trainer writing a program, I tap "use the how-to's cues" on an exercise and edit them,
  instead of typing the basics for every client.
- as someone adding "landmine press" to the shared library, I write three steps and two cues;
  it's marked "waiting for review" until an admin approves it.
- as the library admin, I see the suggested how-to with the entry, fix a typo, and approve.
- as anyone offline in a basement gym, how-tos I've never opened still load.

## content

### what a how-to says
```
setup     1–3 lines   where you stand/sit, grip, what's set where
steps     2–5 lines   the movement, one line per phase
cues      2–4 lines   short, imperative ("drive through the whole foot")
mistakes  1–3 lines   what goes wrong and how to tell ("knees cave in on the way up")
muscles   from LibraryEntry.muscles: first = "mainly", rest = "also"
```
Each line ≤ 120 characters, the whole how-to ≤ 1,200 characters, plain text: no markdown, no
links, no numbers that look like prescriptions (no "3×10"), no medical claims ("safe for bad
knees"), no brand names. Tone: second person, lowercase like the rest of the app, the same
words as `GLOSSARY.md` (set, rep, goal). Example (`goblet squat`):

```json
"goblet squat": {
  "setup": ["hold a dumbbell or kettlebell upright against your chest, elbows under it",
            "feet a little wider than hips, toes turned out slightly"],
  "steps": ["sit down between your heels, keeping the weight against your chest",
            "go as low as you can with your chest up",
            "stand up by pushing the floor away"],
  "cues": ["elbows inside the knees at the bottom", "whole foot on the floor", "chest tall"],
  "mistakes": ["heels lifting: widen the stance or squat less deep",
               "knees caving in on the way up: push them out over the toes"]
}
```

### sourcing and licensing
What we have (from the source CSVs in `local-assets/`, which are gitignored):
- `exercises.csv` (→ `exercises.json`, 707 entries) has `description_en`, `instructions_en`
  (every row, ~350 characters on average) and `image_flat_*` columns (images for ~185 rows).
  Its origin and license aren't recorded anywhere in the repo.
- `Grid view.csv` (→ `grid-view.json`, 73 entries) has an `Example` column of GIF links hosted
  on Airtable, named like `giphy-2.gif`: third-party GIFs with no license; unusable.
- `exercise_dataset.csv` (→ `exercise-dataset.json`, 163 entries, not in `SOURCES`) has only
  name, target, body part and equipment. Its naming matches ExerciseDB, whose media are sold
  under a commercial license.

`scripts/import-exercises.ts` already keeps "only names, muscles, equipment and how the exercise
is logged … never descriptions, instructions, images or anything else" (its header comment). This
phase keeps that rule: **the importer does not start copying instruction text.** Options:

| option | effort | risk |
|---|---|---|
| a. ship `instructions_en` as-is | none | unknown license; text is copyrightable even when the facts aren't. Not without a license. |
| b. find the dataset's license; if it's public domain/MIT/CC0, import it with attribution | small, if found | if it's CC BY-SA (e.g. wger), every how-to and the shared ones inherit share-alike terms; an attribution page is needed either way |
| c. write our own, using the CSV and common coaching knowledge as a checklist of facts | large (~740 × a few minutes), can be spread over slices and drafted with help, then reviewed by a person | none on copyright; quality depends on review |
| d. link out only (no text) | tiny | fails offline, sends the name to a third party |

**Recommend c**, tiered: the 64 curated entries first (they're the templates' and the most
common lifts), then imported entries ranked by how often they appear in the swap suggestions and
templates, then the rest. A missing how-to just shows nothing, so slices ship partial coverage.
Drafts may be written with an assistant but each one is read by a person before merge (a PR
checklist item), and nobody pastes from a source. If the owner can establish (b) for
`exercises.csv`, that changes the cost a lot: open question 2.

### media (videos are a non-goal)
The [animation spike](phase-27-animation-spike.md) compares two original Blender prototypes
and measures five muscle-map loops. The [implementation plan](phase-27-animation-plan.md)
and [phase 40 spec](phase-40-animated-exercise-how-tos.md) propose a separate, opt-in pilot
starting with the dumbbell curl. Phase 27 keeps the written instructions and outbound demo
link while that scope decision is open.

| option | bundle / hosting | offline | privacy / CSP | fit |
|---|---|---|---|---|
| text only | ~0 | yes | nothing new | covers setup and cues; weakest for "what does it look like" |
| static images/diagrams (start + end position, self-hosted SVG or WebP) | 2 × ~740 images: SVG line drawings ~3–8 KB each (~5–10 MB), photos more. Needs an artist or licensed set; `exercises.csv` images cover ~185 and have the same unknown license | only if precached; `workbox.globPatterns` in `vite.config.ts` doesn't include `webp`, so they'd be runtime-cached (first view online) | `img-src 'self'` already allows self-hosted | clear, but the art is the cost |
| external "find a demo" link (opens a web/video search for the exercise name in a new tab) | ~0 | no (says so) | opens only on tap; sends the exercise name, nothing else, to the search site; navigation isn't limited by the CSP | demos without hosting video; quality is whatever the search returns |
| short looping media (GIF/WebM, 2–4 s) | ~100–500 KB each, ~100+ MB for the catalog | no, unless cached one by one | self-hosted only | this *is* "exercise videos" in all but name; against the non-goal |

**Recommend text + the external link** for v1: zero bytes, no art or license to source, and the
link is honest about leaving the app ("search for a demo ↗"). Keep the how-to data shape open
for a later `figure` field so diagrams can be added for the curated 64 if the owner wants them
(open question 1). The link URL is built from a fixed template and the catalog name only, never
from shared-library text (see privacy).

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-panel` …).
One shared component, `HowTo` (`src/ui/howto.tsx`, new), renders a how-to as four short lists
with small uppercase headings like `ExerciseNotes` (`src/ui/notes.tsx`), and a `HowToSheet`
wrapping it in the existing `BottomSheet` (one level, as elsewhere). While the chunk loads the
sheet shows its title and a one-line "loading…" (it's precached, so this is a frame or two).

**logger** (`Logger.tsx`, around `<ExerciseNotes ex={ex} />`, line ~92)
- Under the trainer's notes (or in their place if there are none): a one-line disclosure row
  "how to ›" (h-11, full width, `aria-expanded`). Closed by default, so the set rows don't move
  down and ✓ set complete stays where it was: a hit set is still 2 taps.
- Open shows `HowTo` inline (not a sheet, so it can stay open while logging). Open/closed is
  remembered per exercise name for this session only (React state keyed by `historyKey`), not
  stored.
- The row is absent when the exercise has no how-to (free-text name, or not written yet).
- Superset: each exercise's page has its own row; the strip doesn't change.
- Swapped exercise (`ex.swapOf`): shows the stand-in's how-to.
- Interval timers (`metric: 'interval'`): no row (a timer isn't a library exercise).

**exercise page** (`ExerciseDetail.tsx`, under `<ExerciseNotes ex={ex} />`, line ~110)
- A "how to" card collapsed to its first cue line with "more ›"; tap expands in place. Same
  data, same component.

**exercise form** (`ExerciseForm.tsx`, notes field, line ~166)
- When the name matches a library entry with a how-to and the notes box is empty: a ghost button
  under it, "use the how-to's cues", fills the box with the cues, one per line. The person edits
  from there; nothing is linked afterwards (the notes are the trainer's, copied with the
  program, synced as today). Hidden once the box has text, so it never overwrites.
- The name field's match line ("quads, glutes · dumbbell", `NameField`) gains "· how to ›" when
  there is one; tap opens `HowToSheet`. The suggestion list rows stay one-tap picks; no info
  button on each row (a second target on a 44px row is easy to mis-tap).

**swap sheet** (`SwapTodaySheet`, `src/ui/swap.tsx`)
- Each suggestion row gets a trailing "how to" text button (≥44×44, separate from the row's pick
  area by the row's divider). Opening it swaps the sheet's content to the how-to with a "‹ back"
  row (still one sheet level), since the swap sheet is already a sheet.

**progress page** (`ExerciseProgress`, `Progress.tsx:252`)
- Header area: a "how to ›" link under the chart card when `h.name` resolves to a how-to.

**shared library suggestion** (`ShareToLibrary` in `LibraryPicker.tsx`)
- Under the muscles/equipment chips when "share to the library" is on: "add a how-to
  (optional) ›" opens four small textareas (setup, steps, cues, mistakes), one line per item,
  with the limits shown as a counter. Help text: "everyone will see this once it's approved.
  write it in your own words."
- A pending entry of mine shows its how-to with "waiting for review", like the name does today.

**library review** (`LibraryReview.tsx`, `ReviewItem`)
- The suggested how-to under the fields, editable in the same four textareas; approve sends the
  edited how-to with the rest; "remove how-to" approves the entry without it.

**how-to sheet / card content**
```
how to · goblet squat                               [×]
SET UP     hold a dumbbell … elbows under it
           feet a little wider than hips …
DO IT      1 sit down between your heels …
           2 go as low as you can …
CUES       • elbows inside the knees at the bottom
MISTAKES   • heels lifting: widen the stance …
WORKS      mainly quads · also glutes, adductors
search for a demo ↗                  (if option chosen)
```
Plain text everywhere (`whitespace-pre-wrap` like `ExerciseNotes`), no `dangerouslySetInnerHTML`.

## data model
Built-in how-tos are app data, like the catalog: **no record kind, no Dexie table, no sync, no
migration.** Nothing in space or account records changes; `Exercise.notes` stays as it is.

`src/data/howtos/howtos.json` (new; one file, keyed by `libraryKey(entry.name)`)
```json
{ "format": "workout-guy/howtos@1",
  "howtos": { "goblet squat": { "setup": […], "steps": […], "cues": […], "mistakes": […] } } }
```
One entry per line after `serialize` (like `scripts/import-exercises.ts` does), so diffs per
exercise are readable.

`src/domain/howto.ts` (new, pure)
```ts
export const HOWTO_LIMITS = { line: 120, setup: 3, steps: 5, cues: 4, mistakes: 3, total: 1200 } as const;
export interface HowTo { setup: string[]; steps: string[]; cues: string[]; mistakes: string[] }
export function parseHowTo(raw: unknown): HowTo | undefined; // shape, limits, no control chars, no URLs
export function howToKey(name: string, entries: (LibraryEntry | SharedEntry)[]): string | undefined;
  // findInLibrary(name, entries) → libraryKey(entry.name); aliases resolve, related names don't
export function cuesAsNotes(h: HowTo): string; // cues joined with "\n", ≤ LIMITS.notes
export const demoUrl = (catalogName: string): string; // fixed template, encodeURIComponent; built-ins only
```
`LibraryEntry` gains nothing: the how-to is looked up by key, so `BUILT_IN` (eagerly loaded for
search and history keys) doesn't grow. `SharedEntry` gains `howto?: HowTo` (from the server).

`src/ui/howto.tsx` (new)
- `useHowTo(name)`: `howToKey` against `useLibrary()`; a shared entry's own `howto` if it has
  one, else `await import('../data/howtos/howtos.json')` (cached in a module-level promise) and
  the entry by key.

`src/db/library.ts`
- `Contribution.howto?: HowTo`; `parseContribution` keeps it through `parseHowTo`; the outbox
  and the `library.shared` setting carry it (still JSON in settings, so signing out clears it).
  `MAX_OUTBOX` 50 × ≤1.2 KB is fine for a settings row.

## schema / sync changes (supabase/schema.sql)
Shared library only; space records and `push_records` are untouched.
- `library_exercises`: `add column if not exists howto jsonb` with a check:
  `howto is null or (jsonb_typeof(howto) = 'object' and octet_length(howto::text) <= 4000)`.
- `library_clean` gets `p_howto jsonb default null` and returns a cleaned `howto`: only the keys
  `setup/steps/cues/mistakes`, each an array of strings within the counts, each line trimmed,
  1–120 characters, no control characters, no `://` or `www.` (no links in public text); empty
  → null. Raises `22023` like the other checks.
- `library_submit(p_name, p_metric, p_muscles, p_equipment, p_howto jsonb default null)`: drop
  and recreate (as the file already does for signature changes); a second suggestion of the
  same pending entry by the same person updates its how-to. Limits stay 20/day and 100 pending.
- `library_review(..., p_howto jsonb default null, p_drop_howto boolean default false)`.
- `library_list()` and `library_pending()` return `howto`.
- the grant/revoke list (~line 1006) gets the new signatures; re-run the file before deploying.
- RLS doesn't change: everything still goes through the `security definer` functions.

mixed app versions: an old app calls `library_submit` with four named arguments, which still
resolves (the fifth has a default); its `parseSharedEntry` ignores the extra `howto` field. A new
app on an old server: the five-argument call fails, so `refreshLibrary` keeps the suggestion in
the outbox and retries, as with any other failure. Deploy the SQL first.

## bundle size and lazy loading
- Today the whole catalog JSON (`exercises.json` ~90 KB, `grid-view.json` ~8 KB raw) is in the
  main chunk (`dist/assets/index-*.js` ~630 KB) because `library.ts` imports it eagerly for
  search, `historyKey` and swaps.
- How-tos: ~740 × ~600 bytes ≈ 450 KB raw, ~110–130 KB gzipped. They must **not** join the main
  chunk: `useHowTo` uses a dynamic `import()`, which Vite splits into its own JS chunk (as
  `App.tsx` does for `Sync`, `Welcome`, `Clients`). Workbox's `globPatterns` already include
  `**/*.js`, so the chunk is precached at install and works offline from the first day.
- Precache cost: ~120 KB gzipped on install/update. If that's too much, split per first letter
  (26 chunks, each runtime-cached on first use) at the price of offline gaps; not recommended.
- A size test (vitest over the build, or a script in CI): main chunk grows < 2 KB from this
  phase; the how-to chunk < 600 KB raw. This also starts the "bundle size budget" from the CI
  wish list in `workouts-plan.md`.
- Lazy-loading the catalog itself (the leftover about older iPhones) is separate and not needed
  for this phase; measure after.

## authoring tools
- `scripts/howto-status.ts` (new; Node built-ins only, like the importer): lists catalog entries
  without a how-to, grouped by tier (curated, in templates, rest), and how-tos whose key isn't
  in the catalog. `pnpm howto-status`.
- `docs/howtos/STYLE.md` (new): the shape, limits, tone and the "own words, no pasting" rule,
  and the PR checklist line "each new how-to was read by a person".
- The importer's header comment and behavior stay as they are.

## edge cases
- an alias name ("rdl", "ohp") → the canonical entry's how-to; a `related` name ("seated calf
  raise" → "calf raise") does **not**, it's a different exercise.
- a free-text name with no library match → no row anywhere.
- a catalog entry and a shared entry with the same key can't both exist (`mergeLibrary` keeps the
  built-in), so the built-in how-to wins.
- a shared entry approved without a how-to → no row; a pending one of mine with a how-to → shown
  with "waiting for review" (only to me, as `library_list` already limits).
- a rejected suggestion: its how-to disappears with it on the next `refreshLibrary`.
- an exercise renamed in the form: the how-to follows the new name (looked up on render).
- a trainer's notes that already hold cues + a how-to with the same cues: shown twice; fine, the
  trainer's version is above and labelled "exercise notes".
- the chunk fails to load (corrupt cache, very old service worker): the sheet says "couldn't load
  the how-to" with "try again"; nothing else is affected.
- app update with new how-tos: the new chunk ships with the version; the update toast covers it.
- signed out / no sync configured: built-in how-tos work; the shared-library how-to fields don't
  show (same as `ShareToLibrary` today).
- very long words (German compound in a shared how-to): `break-words` on lines.

## tests
unit (vitest):
- `howto.ts`: `parseHowTo` accepts the example; rejects too many lines, a 121-character line,
  1,201 total, non-strings, control characters, `http://`, `www.`; `howToKey` for name, alias,
  case/spacing, related (none), free text (none); `cuesAsNotes` stays within `LIMITS.notes`;
  `demoUrl` encodes and uses the catalog name.
- data (`howtos.test.ts`): every key in `howtos.json` is a `BUILT_IN` entry's `libraryKey(name)`
  (not an alias); every value passes `parseHowTo`; the 64 curated entries all have one (from
  slice 1 on); no line repeats across all how-tos more than N times (catches copy-paste).
- `db/library.ts`: a contribution with a how-to survives the outbox and `storeShared`; an
  invalid how-to drops the how-to, not the suggestion.
- schema (PGlite, ADR 0001): `library_submit` with a how-to stores the cleaned version; rejects a
  link or an oversized one; the four-argument call still works; `library_review` edits and drops
  the how-to; `library_list` returns it for approved entries and for my pending ones only; a
  non-admin can't call `library_review`.
- build size check: the main chunk has no how-to text (search the built `index-*.js` for a
  distinctive cue string) and the how-to chunk is listed in the service worker's precache
  manifest.

e2e (playwright, 390×844):
- `howto.spec.ts`: from a template, open a curated exercise in the logger → "how to" is closed,
  ✓ logs a set without opening it; open it → setup/cues/mistakes and "mainly quads" show; the
  chunk request happens only after opening. Go offline (`context.setOffline(true)`) on a fresh
  page after install → how-to of a different exercise still opens. Exercise form: an empty notes
  box with "goblet squat" → "use the how-to's cues" fills it; with text, the button is gone.
  Swap sheet: a suggestion's how-to opens and "‹ back" returns to the list.
- `library.spec.ts` (extend, with `fake-supabase.ts`): suggest an exercise with a how-to → shown
  as waiting for review; as admin, edit a cue and approve → visible to another account.

## privacy & security
- built-in how-tos are app content: nothing stored about anyone, nothing synced, so no policy
  change for them.
- shared how-tos are text a person writes for everyone to read. Privacy policy
  (`src/legal/privacy.html`): line 33 "the exercise's name, how it's logged, and the muscles and
  equipment you pick" → add "and the how-to you write, if you write one"; line 84 "only the name,
  how it's logged, and its muscles…" → add "and its how-to"; account deletion (line 101):
  approved how-tos stay in the shared library like approved entries, not linked to any account.
  Update `PRIVACY_UPDATED` in `vite.config.ts`.
- the "find a demo" link (if chosen): opens a third-party site in a new tab
  (`rel="noopener noreferrer"`, and `Referrer-Policy: no-referrer` is already set), only on tap,
  carrying the built-in exercise name and nothing else. The policy gets a sentence: "if you tap
  'search for a demo', your browser opens that search site, which sees the exercise name."
  Shared entries never get the link, so no user text reaches a URL.
- threats: shared how-to text is public, user-written and moderated: rendered as plain text
  only, no links accepted by the server or `parseHowTo`, length-limited on both sides, admin
  review before anyone else sees it, existing rate limits. An admin approving abusive text is
  the residual risk, same as names today. Medical-sounding claims: the style guide and the
  admin review keep them out; a one-line footer on every how-to, "general guidance; your
  trainer's notes come first.", sets expectations.
- licensing: no third-party text or images ship; `STYLE.md` and the PR checklist record that.
  If option (b) is ever used, an attributions section is added to `privacy.html` or an "about".

## glossary (proposed for `GLOSSARY.md`)
- **how-to**: the app's short, generic instructions for a library exercise (setup, steps, cues,
  mistakes). Not editable per program. *Avoid*: tutorial, guide, demo.
- **exercise notes**: (existing) the trainer's cues on one exercise in one program
  (`Exercise.notes`); shown above the how-to and win over it.
- **cue**: one short line telling you what to focus on during a rep; appears in how-tos and,
  typically, in exercise notes.
- **demo link**: the outbound "search for a demo" link on a built-in how-to (only if open
  question 1 picks it).

## open questions
1. Which media, given the "no exercise videos" non-goal? **Recommend text + external "search for
   a demo" link** (no hosting, no art, no license, honest about going online). Alternatives:
   text only (strictest reading of the non-goal), or self-hosted SVG start/end diagrams for the
   curated 64 later (needs drawings and ~0.5 MB). Looping GIF/WebM: recommend no, it's video.
2. Where does `local-assets/exercises.csv` come from, and under what license? If it's public
   domain/MIT/CC0, importing `instructions_en` (with a rewrite pass and attribution) cuts the
   writing from ~740 how-tos to a review. If unknown or share-alike, **recommend writing our
   own** (option c).
3. Is partial coverage OK at release? **Recommend yes**: ship the curated 64 first (no row when
   missing), then fill the rest over a few slices tracked by `pnpm howto-status`.
4. `exercise-dataset.json` (163 entries, not in `SOURCES`, named like ExerciseDB, with dubious
   mappings: "air bike" as an abs `reps_only` exercise): **recommend deleting it** in this
   phase rather than adding 163 more entries to write how-tos for; that resolves the leftover.
5. Should a trainer be able to hide the generic how-to on an exercise (when their cues
   contradict it, e.g. a sumo stance for "deadlift")? **Recommend no for now**: notes come first
   and are labelled; add `Exercise.hideHowTo?: boolean` later if asked (one optional field, no
   migration).
6. Who can write how-tos for shared entries: everyone who suggests, or admins only?
   **Recommend everyone, admin-reviewed** (same as the entry itself); the admin can drop it.
7. Should the how-to chunk be precached (~120 KB gzipped on every install/update) or cached on
   first use? **Recommend precached**: gyms are where the signal is worst.

## files to touch
- `src/data/howtos/howtos.json` (new): the content, tier by tier.
- `src/domain/howto.ts` (+ `howto.test.ts`, `howtos.test.ts`): shape, parse, key, cues, demo URL.
- `src/domain/library.ts`: `SharedEntry.howto?`; `parseSharedEntry` keeps it via `parseHowTo`.
- `src/db/library.ts` (+ test): `Contribution.howto`, outbox/settings carry it.
- `src/sync/runner.ts` / the supabase client wrapper: pass `p_howto` to submit and review.
- `src/ui/howto.tsx` (new): `useHowTo`, `HowTo`, `HowToSheet`, disclosure row.
- `src/ui/screens/Logger.tsx`: disclosure under `ExerciseNotes`.
- `src/ui/screens/ExerciseDetail.tsx`: how-to card.
- `src/ui/screens/ExerciseForm.tsx`: "use the how-to's cues".
- `src/ui/components/LibraryPicker.tsx`: "how to ›" on the match line; how-to fields in
  `ShareToLibrary`/`contribute`.
- `src/ui/swap.tsx`: per-suggestion how-to.
- `src/ui/screens/Progress.tsx`: link on `ExerciseProgress`.
- `src/ui/screens/LibraryReview.tsx`: show/edit/drop the suggested how-to.
- `supabase/schema.sql` (+ PGlite tests): `howto` column, `library_clean/submit/review/list/pending`.
- `src/legal/privacy.html`, `vite.config.ts` (`PRIVACY_UPDATED`).
- `scripts/howto-status.ts` (new), `package.json` script `howto-status`, `docs/howtos/STYLE.md`.
- `src/data/exercises/exercise-dataset.json`: delete (if open question 4 agrees); update the
  leftover lines in `workouts-plan.md`.
- `e2e/howto.spec.ts` (new), `e2e/library.spec.ts`; `GLOSSARY.md` terms above.

## suggested slices
1. **plumbing + curated 64**: `howto.ts`, `howtos.json` with the 64 curated entries, `useHowTo`
   with the lazy chunk, logger disclosure, exercise page card, name-field link, form "use the
   how-to's cues", data tests, size check, `howto.spec.ts`. Delete `exercise-dataset.json`.
2. **media**: whatever open question 1 decides (the demo link is a few lines in `HowTo` plus the
   privacy sentence).
3. **coverage**: `howto-status.ts`, `STYLE.md`, then the imported entries in batches of ~100 per
   PR, swap-sheet and progress-page entry points once most swaps have one.
4. **shared library how-tos**: SQL + PGlite tests, contribution fields, review screen, privacy
   policy lines, `library.spec.ts`.
