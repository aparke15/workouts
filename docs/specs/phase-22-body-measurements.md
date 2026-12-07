# phase 22: body measurements

## goal
A lifter logs tape measurements (waist, hips, chest, arms, thighs) on any day, as **account
records** that follow her across spaces like weigh-ins do (phase 7). The progress tab shows the
latest of each and a chart per site, in cm or in depending on the account's unit. A client can
share them with a trainer, opt-in per trainer, off by default, read-only for the trainer.

## scope
in:
- five fixed sites: waist, hips, chest, arms, thighs. one value per site per day.
- a new **record kind** `bodyMeasurements` in the account **record set**, its own Dexie table.
- log/fix/delete a day's measurements (bottom sheet), undo toast on delete.
- progress tab: latest per site with change, one line chart for the picked site, recent entries.
- trainer view of a client's measurements when shared, through a security-definer function.
- privacy policy update.

out (non-goals for this phase):
- left/right (one "arms" and one "thighs" value; the lifter measures the same side each time).
- custom sites (neck, calves, forearms…), photos (see "progress photos", optional).
- a separate length-unit setting: cm/in is derived from the account's lb/kg (open question 1).
- a measurements button on the workout tab (open question 3).
- JSON/CSV export of measurements: full account export is phase 24.
- goals or targets per site, ratios (waist-to-hip), body-fat estimates from tape.

## user stories
- as a lifter, I log my waist and hips every couple of weeks in a few taps, from the progress tab.
- as a lifter, I fix a typo by re-opening that day, or delete a day and undo within 5 s.
- as a lifter on kg, I see cm; switching my account to lb shows the same history in inches.
- as a lifter, I see each site's latest value and how it moved, and a chart for one site.
- as a client, I choose whether my trainer sees my measurements, separately from my weight.
- as a trainer, on a client's space I see their measurements read-only if they share them,
  and a plain "doesn't share" message otherwise.

## ux
**progress tab** (`src/ui/screens/Progress.tsx`): a `measurements` section right after body
weight, chosen the same way as `BodySection` (own vs `ClientMeasurements` on a client space).
- header row: `measurements` + `+ log` (own only), like `BodyWeight` in `src/ui/components/Body.tsx`.
- empty: `<Empty>` "measure your waist, hips, chest, arms or thighs and the trend shows up here."
  (trainer: "nothing logged yet.")
- tiles: a 3-col grid (2 rows; 5 tiles + nothing) reusing `Stat` from `Body.tsx`: label = site,
  value = latest in the shown unit (`81.5 cm`), sub = change vs the measurement before it
  (`−0.5 since nov 1`) or the date if it's the only one. `—` for a site never measured.
  tiles are buttons (`aria-pressed`) picking the charted site; ≥44px tall, no hover.
- chart: `LineChart` (`src/ui/components/Chart.tsx`) for the picked site; default = the site
  with the most points (waist on a tie). shown only with ≥2 points; with 1 point the tile says
  "measure again to see a trend". tooltip label: date, value + unit.
- recent: the last 5 days as rows: date, then "waist 81.5 · hips 98 …" (only sites present,
  in the stored unit, like weigh-ins show `e.unit`), and a `✕` (own only) →
  `withUndo('measurements for nov 1 deleted', …)` (`src/ui/toast.ts`).
- tokens only (`text-dim`, `bg-panel`, `border-line`): works in every theme, dark by default.

**log measurements sheet** (`LogMeasurementsSheet`, one `BottomSheet`, no nested modal):
- day (`<input type=date max=today>`, defaults to today), then five `NumberInput`s in a 2-col
  grid (waist/hips, chest/arms, thighs) labelled `waist (cm)` etc., `inputMode=decimal`, h-12.
- prefilled from that day's entry when the day changes (same `useEffect` pattern as
  `LogWeightSheet`); "replaces what you logged for nov 1." when one exists.
- unit = the existing entry's unit, else `lengthUnitFor(settings.unit)`.
- save disabled unless ≥1 site is filled and every filled one is in range (see validation).
  clearing every field of an existing day and saving deletes it (as `logBody` does).
- save sits at the bottom of the sheet, in the thumb zone; the sheet scrolls above the keyboard.

**account tab** (`src/ui/screens/Sync.tsx` `SpaceActions`, client role): a second checkbox under
"share my body weight with {who}": **share my measurements with {who}** — "waist, hips, chest,
arms and thighs, shown on your progress for them. off by default; turn it off any time."
Same optimistic `want` state and status toasts ("sharing your measurements with …").

**trainer** (client space, progress tab): `ClientMeasurements` fetches once like
`ClientBodyWeight`; error → "couldn't load {name}'s measurements. check your connection.";
none → "{name} doesn't share their measurements with you, or hasn't logged any."

edge cases: a site logged once then never again (tile shows it, no chart); mixed units across
days (converted for tiles/chart, raw in the recent list); a date in the future is blocked by
`max`; local-only build (no sync) shows everything except the sharing checkbox, as today.

## data model
`src/domain/types.ts`:
```ts
export const MEASURE_SITES = ['waist', 'hips', 'chest', 'arms', 'thighs'] as const;
export type MeasureSite = (typeof MEASURE_SITES)[number];
export type LengthUnit = 'cm' | 'in';
/** A day's tape measurements. One per day: id `m-<date>`; a second save that day replaces it. */
export interface BodyMeasurement extends BaseRecord {
  date: string;              // YYYY-MM-DD, local
  unit: LengthUnit;          // the unit typed in; never rewritten
  waist?: number; hips?: number; chest?: number; arms?: number; thighs?: number;
}
```
**new kind, not an extension of `bodyEntries`** — argued:
- same-day collision: `logBody` (`src/db/account.ts`) `put`s the whole `w-<date>` row; a weigh-in
  on one phone and measurements on another the same day would lose one to last-write-wins, and
  any phone still on the old app would wipe the fields on its next weigh-in.
- old apps show a measurements-only `w-` row as a "—" weigh-in in `BodyWeight`'s recent list.
- `BodyEntry.unit` is `lb|kg`; mixing a second unit into it muddies `bodyTrend`.
- separate sharing consent (below) is only clean if trainers read them through separate rows.
- cost: one `KINDS` entry, one Dexie table, the SQL kind lists (`schema.test.ts` lines 464-465
  fail until they match), one new read function. small.

`src/domain/kinds.ts`: `bodyMeasurements: account<BodyMeasurement>({ noun: 'a body measurement', check })`
placed after `bodyEntries`. check: `DATE.test(date)`, `oneOf(unit, ['cm','in'])`, every
`MEASURE_SITES` field `opt(num(v, lo, hi))` with cm 10–300 / in 4–120, and ≥1 site present.
Unknown fields aren't rejected (same as other kinds). Deletion markers skip the check (`validate.ts`).

**units**: stored as typed (`unit` on the row, like `BodyEntry`). shown in
`lengthUnitFor(settings.unit)`: `kg → cm`, `lb → in`. no stored setting; `AccountSettings` unchanged.

**Dexie** (`src/db/db.ts`): `version(8).stores({ bodyMeasurements: 'id, date, updatedAt, dirty' })`
with an `.upgrade` that deletes every `settings` row whose key starts with `sync.account:`
(`accountCursorKey`, `src/sync/account.ts`). Why: `replicator.ts` `pull` advances the cursor
past rows of kinds it doesn't know (`storable` → `continue`), so a phone still on the old app
that synced after another phone logged measurements would never pull them after updating.
A re-pull is ≤20,000 rows (server cap) and echoes are skipped by `same`. No data migration.

**db** (`src/db/account.ts`): `logMeasurements({ date, unit, sites })` (id `m-<date>`, empty →
soft delete), `deleteMeasurement(id)`, `listMeasurements()` (by date, live only). Undo works via
`withUndo` like weigh-ins.

**export**: not in `src/db/io.ts` (program-only today); phase 24's account export picks the kind
up from `ACCOUNT_KINDS`.

## server (supabase/schema.sql)
- `account_records_kind_check` (line 419) and the kind list in `push_account_records` (line 472):
  add `'bodyMeasurements'`. Required, or every push containing one raises "invalid record" and
  the whole account push fails. Re-runnable: the constraint is already drop/add.
- size: existing 10 KB/record, 500 rows/push, 20,000 records/account cover it (a row is ~200 B).
- `body_shares` (line 421): `alter table … add column if not exists weight boolean not null
  default true, add column if not exists measurements boolean not null default false`. Existing
  rows keep meaning "weight shared"; nobody's measurements become visible without a new opt-in.
- `set_body_share(p_space, p_on)` keeps its signature (old apps call it) and now sets `weight`:
  `insert … on conflict (user_id, space_id) do update set weight = p_on where b.user_id = auth.uid()
  and b.space_id = p_space`, then `delete from public.body_shares b where b.user_id = auth.uid()
  and b.space_id = p_space and not b.weight and not b.measurements`.
- new `set_measurement_share(p_space uuid, p_on boolean)`: same client-role check, same shape on
  the `measurements` column, same tidy-up delete with its `where`.
- `my_body_shares()` adds `and b.weight`; new `my_measurement_shares()` (same, `b.measurements`).
- `shared_body_entries` adds `and b.weight` to its join (so turning weight off while measurements
  stay on still hides weight). new `shared_body_measurements(p_space)`: copy of it with
  `a.kind = 'bodyMeasurements'` and `b.measurements`; trainer role checked every call, client
  must still be a client member, deleted rows left out.
- leaving / removal / account deletion (lines 322, 341, 397) already delete the whole
  `body_shares` row: both flags go. no change, but add a test.
- add the three new functions to the grant loop (line 914): revoke from public/anon, grant to
  authenticated. every update/delete above has a `where` (pg-safeupdate, commit 190818c).

## domain logic
in `src/domain/body.ts` (pure, no Dexie), reusing `atOf`, `round1`, `DAY`:
- `lengthUnitFor(u: Unit): LengthUnit` — kg→cm, lb→in.
- `convertLength(n: number, from: LengthUnit, to: LengthUnit): number` — ×/÷ 2.54 exactly.
- `measureRange(u: LengthUnit): [number, number]` — cm [10, 300], in [4, 120]; shared by the
  kind check and the sheet's save button.
- `siteSeries(entries: BodyMeasurement[], site: MeasureSite, unit: LengthUnit): MeasurePoint[]`
  — live entries that have `site`, oldest first, `{ date, at, value: round1(convert) }`.
- `siteChange(points: MeasurePoint[], days?: number): { change: number; since: string } | undefined`
  — latest minus the previous point (no `days`), or minus the latest point at or before
  `last.at − days·DAY + DAY/2` (same DST-safe rule as `trendChange`). undefined if none.
- `latestSites(entries, unit): Partial<Record<MeasureSite, MeasurePoint>>` — per site, its
  newest value (sites may come from different days).
- `chartSite(entries): MeasureSite` — most points, `MEASURE_SITES` order on a tie.

worked examples:
- `convertLength(32, 'in', 'cm')` = 81.28 → shown 81.3; `convertLength(81.3, 'cm', 'in')` =
  32.0079 → shown 32. round-trips are display-only; stored values are never rewritten.
- `[m(11-01, cm, waist 82), m(11-15, in, waist 32), m(12-01, cm, waist 80)]` in cm →
  waist series 82, 81.3, 80. `siteChange(s)` = −1.3 since nov 15; `siteChange(s, 30)` = −2 since
  nov 1; `siteChange(s, 60)` = undefined.
- sparse: thighs only on 11-01 → series length 1, `siteChange` undefined, tile shows the value
  and date, no chart. hips never → `latestSites` has no `hips`, tile shows "—".
- deleted 11-15 → excluded from every series.
- no averaging: tape measurements are weekly or rarer and don't swing like scale weight, so the
  raw points are the trend (unlike `bodyTrend`'s 7-day average).

## files to touch
- `src/domain/types.ts` — `MEASURE_SITES`, `MeasureSite`, `LengthUnit`, `BodyMeasurement`.
- `src/domain/kinds.ts` — `bodyMeasurements` account kind + check.
- `src/domain/body.ts` (+ `body.test.ts`) — functions above.
- `src/db/db.ts` — Dexie v8 table + cursor reset.
- `src/db/account.ts` (+ `account.test.ts`) — log/delete/list measurements.
- `src/sync/supabase.ts` — `myMeasurementShares`, `setMeasurementShare`, `sharedBodyMeasurements`.
- `src/sync/runner.ts` — `setMeasurementShare(on)`, `clientMeasurements()` (validated with
  `isValidAccountRecord('bodyMeasurements', d)`), `measurementShares` in sync status.
- `src/sync/status.ts` — `measurementShares?: ID[]`.
- `src/sync/account.ts` — doc comment only (kinds come from `ACCOUNT_KINDS`).
- `src/ui/components/Body.tsx` — `LogMeasurementsSheet`, `Measurements`, `MyMeasurements`,
  `ClientMeasurements` (or a new `Measurements.tsx` if Body.tsx passes ~400 lines).
- `src/ui/screens/Progress.tsx` — measurements section after body weight.
- `src/ui/screens/Sync.tsx` — second sharing checkbox.
- `supabase/schema.sql` — kind lists, `body_shares` flags, three functions, grants.
- `src/sync/schema.test.ts` — sharing/consent tests.
- `src/legal/privacy.html` — see below.
- `GLOSSARY.md` — **Account records**: "body weight entries, body measurements, account settings
  and saved timers".
- `README.md`, `workouts-plan.md` — "re-run schema.sql"; move 22 to done.
- `e2e/body.spec.ts` — flows below.

## tests
unit (vitest):
- `body.test.ts`: `convertLength` both ways; `siteSeries` sorts, converts, skips deleted and
  entries without the site; `siteChange` previous / 30 days / none; `latestSites` picks
  per-site newest across days; `chartSite` tie-break; `lengthUnitFor`.
- `validate.test.ts`: accepts one site; refuses none, bad unit, 400 cm, 3 in, bad date;
  accepts a deletion marker with no fields.
- `account.test.ts`: `logMeasurements` replaces the day, empty soft-deletes, sets `dirty`;
  `listMeasurements` order; `logBody` and `logMeasurements` on the same day don't touch each other.
- `db` upgrade test: opening v7 data at v8 clears `sync.account:*` cursors, keeps others.
- `schema.test.ts` (PGlite, ADR 0001): kind lists match (existing assertion); a pushed
  measurement round-trips; trainer gets nothing until `set_measurement_share(on)`; weight share
  alone doesn't expose measurements and vice versa; an existing pre-phase row (inserted as owner
  without flags) shares weight only; turning both off deletes the row; leave/remove/
  `delete_account` end both; non-trainer calling `shared_body_measurements` raises 42501.
- replicator: an unknown-kind row pulled before upgrade is pulled again after the cursor reset.

e2e (playwright, 390×844, `e2e/fake-supabase.ts` runs the real schema):
- own: progress → `+ log` in measurements → waist 82, hips 98 → tiles show `82 cm`; log another
  day → chart appears; delete a day → undo toast → undo restores it.
- units: account kg→lb, tiles show inches.
- follows the account: second phone signs in, sees the same measurements (extend test 1).
- sharing: client shares weight only → trainer sees weight, "doesn't share their measurements";
  client ticks measurements → trainer reload sees `82 cm` with no `+ log`; untick → gone.

## privacy & security
privacy policy (`src/legal/privacy.html`):
- new bullet after body weight: "**Body measurements, if you log them:** your waist, hips,
  chest, arm and thigh measurements for each day you measure. This is health information, so
  it's kept to your account and shared with a trainer only if you turn that on (see below)."
- trainer paragraph (line 59-62): they see measurements only if you choose **share my
  measurements**, separately from body weight; same off-by-default / stops-on-leave wording.
- trainer links bullet (line 42): "which trainers you share your body weight or measurements with".
- deletion paragraph (line 85): add "body measurements".

threat notes:
- consent creep: one toggle covering both would silently expose measurements to every trainer a
  client already shares weight with; the `measurements default false` column prevents that.
- trainer reads go only through security-definer functions that re-check `member_role` and the
  client's membership each call; `account_records` stays owner-only under RLS; no direct grant.
- an old app calling `set_body_share` only ever touches the `weight` flag.
- validation on both ends: `KINDS` check on pull/import; server caps size and count. range
  checks stop absurd values; the server stores jsonb as-is (same as weigh-ins).
- no new third parties, no URLs with data, nothing in logs.

## open questions
1. separate cm/in setting, or derive from lb/kg? **recommend derive** (kg→cm, lb→in); add a
   setting only if someone lifts in kg and measures in inches.
2. one sharing toggle (plan's "same opt-in") or a second one? **recommend a second checkbox**
   on the same `body_shares` row: no existing consent widens silently.
3. a "log measurements" button on the workout tab? **recommend no**: weekly-at-most data, and
   the workout tab's thumb zone is for training; log from the progress tab.
4. one chart with a site picker, or five stacked charts? **recommend one chart + tile picker**:
   keeps the progress tab short at 390px.
5. left and right arms/thighs? **recommend no** for now; add `armsR`/`thighsR` later if asked.

## suggested slices
1. **domain + local**: types, kind, Dexie v8 (+ cursor reset), `body.ts` functions, db
   functions, kind lists in `schema.sql`, unit tests. no UI yet; ships safely.
2. **own UI**: log sheet, progress section, undo delete, glossary/plan, privacy bullet, e2e own +
   units + second phone.
3. **sharing**: `body_shares` flags, `set_measurement_share`, `my_measurement_shares`,
   `shared_body_measurements`, account checkbox, trainer view, privacy trainer paragraph,
   PGlite + e2e sharing tests, security review.
