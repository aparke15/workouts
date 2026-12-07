# phase 23: trainer workflow

## goal
Give a trainer with many clients what they need without opening each client's space: a tagged
program library to assign from (to several clients at once, with per-client results), a short
weekly check-in from each client, and flags on the clients overview (missed planned days, a
program ending with nothing queued, stalled lifts once phase 21 lands). Trainer comments shrink
to one reply per lifter's workout note (exercise + week), not a thread.

## scope
in:
- tags on programs (the trainer's library), a filter on the programs screen; tags stay home on assign.
- bulk assign hardening: it already takes many spaces (`assignProgram(programId, spaceIds[])`,
  `src/sync/runner.ts`; checkbox list in `AssignSheet`, `src/ui/screens/Programs.tsx`). Add
  "all clients", per-client results, carry on past a failed client, retry the failed ones.
- `checkIns`: a new space record kind, written by the client in their trainer's space.
- overview flags + check-in + "notes to answer" line on each client card (`src/ui/screens/Clients.tsx`).
- `noteReplies`: a new space record kind, one trainer reply per exercise + week.

out (non-goals): chat or multi-message threads, read receipts, push notifications (phase "later,
maybe"), comments on a whole workout or day, check-ins for individuals with no trainer, check-in
trends/charts, folders (tags cover it), any social feature.

## user stories
- as a trainer, I tag programs ("hypertrophy", "beginner") and filter my library by tag.
- as a trainer, I assign one program to 6 clients in one go; if one fails I see who and retry them.
- as a client, I fill in a 10-second check-in once a week (sleep, soreness, energy, a line of text).
- as a trainer, I see each client's latest check-in beside their days trained, and flags for who
  missed planned days, whose program ends with nothing queued, and (phase 21) who has stalled.
- as a trainer, I reply to a client's workout note on an exercise; the client sees it under that
  note and next time they do the exercise ("last time … · coach: …").

## ux
**programs screen (trainer's own space, canEdit)** — `Programs.tsx`
- tag chips row above the groups when any program has tags: "all" + one chip per tag (sorted,
  counts). Tapping filters every group (up next / inactive / past); one tag at a time. Wraps on
  wide screens; scrolls horizontally (`no-scrollbar`) at 390px. Selected chip: `bg-ink text-on-ink`.
- `ProgramSheet` gains "tags": closes the sheet and opens `TagSheet` (same one-level pattern as
  `naming`/`assigning`). TagSheet: existing tags as toggle chips, a text field + "add". Lowercase,
  trimmed, ≤ 30 chars, ≤ 10 per program. Not shown in a client's space (the client never sees tags).
**assign sheet** — `AssignSheet` in `Programs.tsx`
- "all clients" checkbox above the list (indeterminate when some picked). Hidden with one client.
- while assigning: the button reads "assigning 2 of 6…"; each row gets a status (✓ / failed + reason).
- on finish: all ok → toast + close (as now). Some failed → stay open, failed rows stay picked,
  others unpicked and marked ✓; button becomes "retry 2 clients"; toast "assigned to 4 of 6".
- offline: unchanged ("you're offline. assigning needs a connection.").
**check-in (client)** — `Today.tsx` + new `src/ui/checkIn.tsx`
- shown only when the shown space's role is `client`. A card on the workout tab, "weekly check-in"
  with "how's this week?", when this week has none; once filled it collapses to one line
  ("checked in: sleep 4 · soreness 2 · energy 3", tap to edit). Editable until the week ends.
- bottom sheet: three `Segmented` rows 1–5 with end labels (sleep: poor…great; soreness:
  none…very sore; energy: low…high), a 2-row textarea ("anything your trainer should know"),
  "save". Any one field is enough. Clearing all + save deletes it with an undo toast (`withUndo`).
- 44px targets, works in every theme (tokens only: `border-line`, `text-dim`, `bg-raised`).
**clients overview** — `Clients.tsx`
- per card, below the weeks bars: adherence "last week 2/3 planned days"; the latest check-in
  (this week's, else last week's labelled "last week"; "no check-in this week" in `text-dim`);
  free text clamped to 2 lines; flags as small pills in `text-miss`/`border-miss`:
  "missed 1 day last week", "strength ends in 1 week, nothing queued", "2 lifts stalled" (phase 21);
  "3 notes to answer" when client notes from the last 7 days have no reply.
- sort gains "needs attention" (flag count desc, then quietest). Wide screens (`md:`): cards in a
  2-column grid, `lg:` 3. Cards stay one button (open the space), as now.
- clients that haven't joined (`members < 2`) or couldn't load show no flags (as today).
**reply to a note (trainer)** — `ExerciseDetail.tsx`, `src/ui/notes.tsx`
- under the read-only `WorkoutNote` for the selected week, when the shown space role is `trainer`
  and not personal and the week has a note: a "reply" textarea, saved on blur like the note.
  Blank deletes (undo toast). Same `LIMITS.exerciseNote` (2000).
- client: `WorkoutNote` shows "coach: …" under that week's note in the logger; `earlierNote`'s
  "last time" line adds the reply.

## data model
`src/domain/types.ts`
```ts
interface Program { …; /** The trainer's library tags. Never copied on assign. */ tags?: string[] }
/** A client's weekly check-in, in their trainer's space. One per week: id checkInIdFor(weekStart). */
interface CheckIn extends BaseRecord {
  /** The client's local Sunday that starts the week, YYYY-MM-DD (overview weeks run Sun–Sat). */
  weekStart: string;
  sleep?: Rating; soreness?: Rating; energy?: Rating;   // type Rating = 1 | 2 | 3 | 4 | 5
  text?: string;                                        // ≤ LIMITS.checkIn (1000)
}
/** The trainer's reply to a workout note. Id noteReplyIdFor(exerciseId, week). */
interface NoteReply extends BaseRecord { programId: ID; exerciseId: ID; week: number; text: string }
```
- ids (`src/domain/ids.ts`): `checkInIdFor = (weekStart) => \`checkin-${weekStart}\``,
  `noteReplyIdFor = (exerciseId, week) => \`${exerciseId}:w${week}:reply\``. Fixed ids so two
  phones update one record (same as `exerciseNoteIdFor`).
- `src/domain/kinds.ts`: both are **space records**, in the client's space. Push order: after
  `exerciseNotes`. `checkIns`: `clientWritable: true`, new `trainerWritable: false`.
  `noteReplies`: `clientWritable: false`. Add `trainerWritable` to `KindDef` (default true) and
  export `TRAINER_UNWRITABLE`. Checks: `checkIns` → `DATE.test(weekStart)`, each rating
  `opt(int(v,1,5))`, `opt(str(text, LIMITS.checkIn))`, at least one field set; `noteReplies` → like
  `exerciseNotes`. `programs` check adds `opt(tags, array ≤ 10 of str ≤ 30)`.
- Dexie (`src/db/db.ts`, now at version 7): the next free version (8 unless phases 20–22 took it)
  adds `checkIns: 'id, weekStart, updatedAt, dirty'`; if replies ship in a later PR, the one after
  adds `noteReplies: 'id, programId, exerciseId, updatedAt, dirty'`. `tags` needs no index (filter in
  memory). Undo, tx, sync and import take kinds from the registry, so they pick these up.
- why the client space, not account records: a check-in is written *for* that trainer, so writing
  it is the consent; the trainer reads it with the same `spaceRecords` call the overview already
  makes; RLS is membership ("members read records"). A client of two trainers checks in per space.
- export/import (`src/db/io.ts`): `noteReplies` join `exerciseNotes` in the program export
  (optional field, older files still parse). `checkIns` aren't program-bound: left to phase 24's
  full export. `tags` travel with the program record.
- deleted-program hiding: replies follow `liveTraining`'s rule (hidden when their program is
  deleted). Check-ins have no program. Tags of a deleted program drop out of the chip row.
- `copyForAssigning` (`src/domain/assign.ts`) strips `tags` next to `draft`/`endedAt`.

## server (supabase/schema.sql)
1. `records_kind_check`: add `'checkIns', 'noteReplies'` (re-created constraint, so re-runs upgrade).
2. `push_records`, client allow-list: add `'checkIns'` (not `noteReplies`). `schema.test.ts`'s
   `notInList` check keeps it equal to `CLIENT_WRITABLE`.
3. `push_records`, trainer: a `checkIns` row from role `trainer` is **refused per row**
   (`update pg_temp.incoming i set refused = 'not yours' where i.refused is null and i.kind =
   'checkIns' and v_role = 'trainer'`), so the rest of the push lands (phase 19 rule). This also
   covers personal spaces (the owner's role there is `trainer`). New test lists it against
   `TRAINER_UNWRITABLE`.
4. `leave_space` and `remove_client`: blank the space's check-ins to deletion markers (wellbeing
   data shouldn't outlive the relationship; logs still stay, as today):
   `update public.records r set data = jsonb_build_object('id', r.data->'id', 'weekStart',
   r.data->'weekStart', 'createdAt', r.data->'createdAt', 'updatedAt', v, 'deletedAt', v),
   updated_at = v, rev = nextval('public.records_rev') where r.space_id = p_space and r.kind =
   'checkIns'` (v = `greatest(now_ms(), r.updated_at + 1)`), under the space's advisory lock.
   Replies stay (they're the trainer's).
5. `delete_account` already strips every field outside its keep-list from rows the account
   created — covers check-in text and ratings; add a test.
- RLS: no new policies; both kinds are read through "members read records". Sizes: existing
  100 KB/record, 500 rows/push, 100,000/space limits apply; app-side limits are far smaller.
- bulk assign: **many pushes, no new RPC.** Each client's copy has its own ids and state writes,
  big programs already need several 400-row pushes (`ASSIGN_BATCH`), and `push_records` serializes
  per space anyway; an RPC would duplicate its validation for no atomicity gain. Program record
  last (as now) keeps a cut-off copy invisible.
- every new update has a `where` (Supabase pg-safeupdate; phase 19).

## domain logic
`src/domain/clients.ts` (pure, tested in `clients.test.ts`):
- extend `ClientRecords` with `checkIns: CheckIn[]`, `notes: ExerciseNote[]`, `replies: NoteReply[]`
  and `ClientSummary` with `lastWeek?: { planned: number; done: number }`, `checkIn?: { c: CheckIn;
  thisWeek: boolean }`, `flags: ClientFlag[]`, `toAnswer: number`.
- `type ClientFlag = { kind: 'missed'; missed: number; planned: number } | { kind: 'ending';
  type: ProgramType; name: string; weeksLeft: number } | { kind: 'stalled'; exercises: string[] }`.
- `plannedDays(r, program): Day[]` — the program's live days with ≥1 live, not swapped-out
  exercise (`deletedAt`/`replacedById` unset).
- `lastWeekAdherence(r, now)` — last *complete* Sun–Sat week (trainer local time, the same
  `startOfWeek` the bars use, so bars and flags agree). For each current program (`activeOf`)
  whose state dates from before that week began (`stateAt < weekStart`, or 0 for legacy):
  planned = `plannedDays.length`; done = distinct `(dayId, week)` pairs of its training dated in
  that week, capped at planned. Needs `programId`/`dayId` on `Done` (`src/domain/calendar.ts`,
  `trainingByDay`: add both fields). Sum over programs. Flag `missed` when done < planned.
  - example: "strength a/b/c" current since Nov 1; Nov 29–Dec 5: A Mon, B Wed, A again Fri →
    pairs {A·w4, B·w4} → 2/3 → "missed 1 day last week". Finished w3's C Sun and w4's A, B → 3/3.
  - time zones: buckets are the trainer's local days (as `summarizeClient` already does). A client
    3 h behind finishing Sat 22:00 lands in the trainer's Sunday: a false "missed" for that week
    at most. Accepted; noted in the card's aria text as "by your time".
- `endingSoon(r)` — for each lineup with no `next` (`lineup`, `programState.ts`): lastWeek = max
  `week` of that program's live logs in the read window (overview reads 5 weeks); weeksLeft =
  `program.weeks − lastWeek`; flag when `lastWeek > 0 && weeksLeft <= ENDING_WEEKS` (= 1).
  Example: 8 weeks, logs to week 7 → "ends in 1 week"; week 8 → "in its last week"; week 6 → none.
  Why not `currentWeek` (`progress.ts`): it needs every set plan of every client, too heavy for
  the overview (`spaceRecords` caps at 5000 rows).
- `latestCheckIn(checkIns, now)` — this week's (`weekStartKey(now)` equal), else last week's, else none.
- `notesToAnswer(notes, replies, programs, now)` — live client notes updated in the last 7 days,
  not deleted-program, with no live reply or a reply older than the note.
- `weekStartKey(t): string` — local Sunday as YYYY-MM-DD; shared by the check-in writer and reader.
- stalled: `flagsFor(r, now, stalled?: (r) => string[])`. Phase 21 adds `stalledLifts` (its
  file); `runner.ts` passes it in once it exists. Five weeks of logs already cover its 3-week
  window. Until then no `stalled` flag is produced; the union, pill and sort already handle it.
- `sortNeedsAttention(rows)` — flags desc, then `lastTrained` asc, then name.
`src/domain/library.ts` or new `src/domain/tags.ts`: `cleanTag(s)`, `allTags(programs)`,
`withTag(entries, tag)`.
`src/sync/runner.ts`:
- `clientOverview`: add `'checkIns', 'exerciseNotes', 'noteReplies'` to the `recent` read (since
  5 weeks), no extra round trip.
- `assignProgram` → returns `{ ok: ID[]; failed: { space: ID; error: string }[]; promoted: ID[] }`,
  4 clients at a time (like `clientOverview`), never throws for one client's failure.

## files to touch
- `src/domain/types.ts` — `CheckIn`, `NoteReply`, `Rating`, `Program.tags`.
- `src/domain/kinds.ts` — two kinds, `trainerWritable`, `TRAINER_UNWRITABLE`, tags check.
- `src/domain/checks.ts` — `LIMITS.checkIn`, `LIMITS.tag`, `tags` checker.
- `src/domain/ids.ts` — `checkInIdFor`, `noteReplyIdFor`.
- `src/domain/clients.ts` — adherence, flags, check-in, notes to answer, sort.
- `src/domain/calendar.ts` — `programId`/`dayId` on `Done`.
- `src/domain/assign.ts` — strip tags.
- `src/domain/tags.ts` — tag helpers.
- `src/db/db.ts` — Dexie version(s) for the two tables.
- `src/db/checkIns.ts` — `checkInFor(weekStart)`, `setCheckIn(...)` (blank deletes).
- `src/db/notes.ts` — `noteReply`, `setNoteReply`; `earlierNote` returns the reply too.
- `src/db/repo.ts` — `setProgramTags`.
- `src/db/io.ts` — `noteReplies` in program export/import.
- `src/sync/runner.ts` — overview reads, assign results.
- `supabase/schema.sql` — kinds, allow-list, trainer refusal, leave/remove blanking.
- `src/ui/checkIn.tsx` — card + sheet. `src/ui/screens/Today.tsx` — mount it for clients.
- `src/ui/screens/Clients.tsx` — adherence, check-in, flags, sort, grid.
- `src/ui/screens/Programs.tsx` — tag chips, TagSheet, assign results/all/retry.
- `src/ui/notes.tsx`, `src/ui/screens/ExerciseDetail.tsx`, `src/ui/screens/Logger.tsx` — replies.
- `src/legal/privacy.html` — check-ins, replies, tags.
- `README.md` — re-run `schema.sql` note.

## tests
unit (vitest):
- `clients.test.ts`: adherence (worked examples above, mid-week program start skipped, DST week,
  repeats capped, deleted program ignored); ending (8-week cases, queued next → no flag, no logs
  → no flag); latest check-in (this / last / none); notes to answer; needs-attention sort;
  `stalled` passed in shows up.
- `calendar.test.ts`: `Done` carries `programId`/`dayId`.
- `assign.test.ts` (db): copy has no `tags`.
- `validate.test.ts`: check-in ratings out of 1–5, empty check-in, long text, bad `weekStart`, tags.
- `db/checkIns.test.ts`, `db/notes.test.ts`: write, blank deletes, undo restores, reply in `earlierNote`.
sync (PGlite, real schema, ADR 0001) in `schema.test.ts` / `engine.test.ts`:
- client pushes `checkIns` ok; client `noteReplies` refused (whole push, as other trainer kinds);
  trainer `checkIns` refused per row while the rest of the push lands; `TRAINER_UNWRITABLE`
  matches the SQL.
- `leave_space` / `remove_client` turn check-ins into deletion markers with new revs (a trainer
  phone pulling drops them); logs untouched. `delete_account` strips check-in text.
- assign to 3 spaces where one is no longer the trainer's: two land, one reported failed.
e2e (playwright, 390×844, `e2e/fake-supabase.ts`):
- `trainer.spec.ts`: trainer tags a program, filters by it, assigns to two clients ("all clients");
  client checks in; trainer's overview shows the check-in and "2/3"-style adherence; client
  writes a note, trainer replies from the exercise page, client sees "coach:" in the logger.
- extend `assign.spec.ts`: a failed client stays picked with "retry".

## privacy & security
- privacy policy (`src/legal/privacy.html`): "What we store" adds weekly check-ins (sleep,
  soreness and energy ratings, free text) and trainers' replies to workout notes; "Who can see it":
  check-ins go to that space's trainer only; "Keeping and deleting": check-ins are deleted when you
  leave a trainer, are removed, or delete your account. Ratings about soreness/sleep may count as
  health data (GDPR art. 9): consent is the act of checking in, stated on the sheet ("your trainer
  sees this").
- threats: a trainer forging a client's check-in (server refuses `checkIns` from trainers); a
  client forging a reply (not client-writable); a trainer reading check-ins after the client
  leaves (blanked server-side; the trainer's phone drops them on pull); tags leaking private
  labels to clients (stripped in `copyForAssigning`, tested); free text rendered as text by React,
  never HTML; size caps on both sides. Existing gap, unchanged: a trainer can overwrite a client's
  `exerciseNotes` (trainers may write every kind but `checkIns`) — see open question 4.

## open questions
1. trainer comments worth it, or do exercise notes cover it? **recommend: keep, minimal** — notes
   (phase 17) carry cues (`Exercise.notes`) and the lifter's side; the missing piece is the
   trainer answering a specific week. One `noteReplies` record per exercise + week, trainer-only,
   no threads; the client answers by editing their note. Revisit threads only if asked.
2. folders or tags? **recommend tags** (a program can be "beginner" and "hypertrophy"); a folder
   is just one tag.
3. check-ins in the client space or as account records shared opt-in like body weight?
   **recommend client space**: written for that trainer, read in the overview's existing call.
4. stop trainers writing `exerciseNotes`? **recommend yes, in a later hardening pass** (a trainer
   logging for a client in person on their own phone would lose that), not in this phase.
5. "missed" threshold: any missed day, or ≥ 2? **recommend any**, but only for the last complete
   week and programs current all that week, so it's rare and actionable.
6. keep check-ins after a client leaves? **recommend delete** (blanked), unlike logs.

## suggested slices
1. **library tags + bulk assign results** — `Program.tags`, chips, TagSheet, strip on assign,
   "all clients", per-client results and retry. No schema change.
2. **overview flags (missed, ending)** — `Done` ids, adherence, ending soon, needs-attention sort,
   wide grid, `stalled` slot ready for phase 21. No schema change.
3. **weekly check-ins** — kind, Dexie version, SQL (kind, allow-list, trainer refusal, leave/remove
   blanking), client card + sheet, overview line, privacy policy.
4. **note replies** — kind, Dexie version, SQL kind, reply box on the exercise page, "coach:" in the logger and
   last-time line, "notes to answer" on the overview, program export.
5. **stalled flag** (after phase 21) — pass `stalledLifts` into `flagsFor`; one e2e assertion.
