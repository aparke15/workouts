# phase 23: trainer workflow

> **decided (owner, 2026-12-07)** — see "open questions" for each answer. The big change from the
> first draft: check-ins are **account records** shared opt-in per trainer (like body weight), not
> client-space records. Also: "missed" needs 2+ missed days; trainers are locked out of clients'
> `exerciseNotes` in this phase and answer through `noteReplies`; one-off workouts (hidden program
> `one-offs`, PR #28) never count as a program for flags. PR #30's pull cursor catches new kinds
> up on its own, so no cursor reset is needed.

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
- `checkIns`: a new **account record** kind (the client's own, like body weight), shared with
  each trainer opt-in, per trainer.
- overview flags + check-in + "notes to answer" line on each client card (`src/ui/screens/Clients.tsx`).
- `noteReplies`: a new space record kind, one trainer reply per exercise + week.

out (non-goals): chat or multi-message threads, read receipts, push notifications (phase "later,
maybe"), comments on a whole workout or day, check-ins for individuals with no trainer, check-in
trends/charts, folders (tags cover it), any social feature.

## user stories
- as a trainer, I tag programs ("hypertrophy", "beginner") and filter my library by tag.
- as a trainer, I assign one program to 6 clients in one go; if one fails I see who and retry them.
- as a client, I fill in a 10-second check-in once a week (sleep, soreness, energy, a line of text),
  and choose whether my trainer sees my check-ins. They're mine: leaving a trainer keeps them.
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
  Under the fields: a checkbox **"share my check-ins with {trainer}"** for the shown space's
  trainer (off until ticked; saved at once, like the body weight share). With it off the sheet
  says "only you see this". The account tab lists it beside "share my body weight".
- one check-in per week per account: a client of two trainers checks in once and shares it with
  either, both or neither.
- 44px targets, works in every theme (tokens only: `border-line`, `text-dim`, `bg-raised`).
**clients overview** — `Clients.tsx`
- per card, below the weeks bars: adherence "last week 2/3 planned days"; the latest check-in
  (this week's, else last week's labelled "last week"; "no check-in this week" in `text-dim`);
  free text clamped to 2 lines; a client who doesn't share check-ins shows "doesn't share
  check-ins" in `text-dim`; flags as small pills in `text-miss`/`border-miss`:
  "missed 2 days last week", "strength ends in 1 week, nothing queued", "2 lifts stalled" (phase 21);
  "3 notes to answer" when client notes from the last 7 days have no reply.
- sort gains "needs attention" (flag count desc, then quietest). Wide screens (`md:`): cards in a
  2-column grid, `lg:` 3. Cards stay one button (open the space), as now.
- clients that haven't joined (`members < 2`) or couldn't load show no flags (as today).
**reply to a note (trainer)** — `ExerciseDetail.tsx`, `src/ui/notes.tsx`
- under the read-only `WorkoutNote` for the selected week, when the shown space role is `trainer`
  and not personal and the week has a note: a "reply" textarea, saved on blur like the note.
  Blank deletes (undo toast). Same `LIMITS.exerciseNote` (2000).
- a trainer in a client's space never edits the client's workout note (the server refuses it, see
  server): where the logger would show the note box, a trainer sees the client's note read-only
  and the reply box instead. That includes a trainer logging a session for the client in person
  on their own phone: the sets log as before, but what they'd have noted goes in the reply.
- client: `WorkoutNote` shows "coach: …" under that week's note in the logger; `earlierNote`'s
  "last time" line adds the reply.

## data model
`src/domain/types.ts`
```ts
interface Program { …; /** The trainer's library tags. Never copied on assign. */ tags?: string[] }
/** A weekly check-in: the account's own (account record). One per week: id checkInIdFor(weekStart). */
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
- `src/domain/kinds.ts`: `checkIns` is an **account record** (`account(...)`), synced with body
  weight, settings and timers (`src/sync/account.ts`). `noteReplies` is a **space record** in the
  client's space, pushed after `exerciseNotes`, `clientWritable: false`. Add `trainerWritable` to
  space `KindDef`s (default true); `exerciseNotes` gets `trainerWritable: false` and the registry
  exports `TRAINER_UNWRITABLE` (kinds a trainer may not write in a client's space; their own
  personal space is theirs). Checks: `checkIns` → `DATE.test(weekStart)`, each rating
  `opt(int(v,1,5))`, `opt(str(text, LIMITS.checkIn))`, at least one field set; `noteReplies` → like
  `exerciseNotes`. `programs` check adds `opt(tags, array ≤ 10 of str ≤ 30)`.
- Dexie (`src/db/db.ts`, at version 7): version 8 adds `checkIns: 'id, weekStart, updatedAt, dirty'`;
  version 9 (slice 4) adds `noteReplies: 'id, programId, exerciseId, updatedAt, dirty'`. `tags` needs
  no index (filter in memory). Undo, tx, sync and import take kinds from the registry, so they pick
  these up; the pull cursor stores its kinds (PR #30), so the new kinds catch up with no reset.
- why account records (owner's call, over the first draft's client space): a check-in is about the
  client, not about one trainer's program. It stays theirs when they leave a trainer, a client of
  two trainers checks in once, and seeing it is the client's choice per trainer, like body weight
  (phase 7), instead of being implied by membership.
- export/import (`src/db/io.ts`): `noteReplies` join `exerciseNotes` in the program export
  (optional field, older files still parse). `checkIns` aren't program-bound: they're account
  records, left to phase 24's full export. `tags` travel with the program record.
- deleted-program hiding: replies follow `liveTraining`'s rule (hidden when their program is
  deleted). Check-ins have no program. Tags of a deleted program drop out of the chip row.
- `copyForAssigning` (`src/domain/assign.ts`) strips `tags` next to `draft`/`endedAt`.

## server (supabase/schema.sql)
check-ins (slice 3):
1. `account_records_kind_check` and `push_account_records`' kind list: add `'checkIns'`.
2. sharing rides on an extended share row: `body_shares` gets per-data flags,
   `weight boolean not null default true` and `check_ins boolean not null default false` (`add
   column if not exists`, so re-runs upgrade). Existing rows keep meaning "weight shared"; nobody's
   check-ins become visible without a new opt-in. Phase 22's `measurements` flag is one more column
   on the same row, with its own `set_…_share` / `my_…_shares` / `shared_…` functions.
   - `set_body_share(p_space, p_on)` keeps its signature (old apps) and now sets `weight`; new
     `set_check_in_share(p_space, p_on)` sets `check_ins`. Both: client role checked, `insert … on
     conflict (user_id, space_id) do update set <flag> = p_on where …`, then delete the row when
     every flag is off (`where b.user_id = auth.uid() and b.space_id = p_space and not b.weight
     and not b.check_ins`).
   - `my_body_shares()` adds `and b.weight`; new `my_check_in_shares()` (`and b.check_ins`).
   - `shared_body_entries` adds `and b.weight`.
   - new `shared_check_ins(p_since text)`: for the caller as trainer, every client space they
     train whose client shares check-ins, that client's live `checkIns` with `weekStart >= p_since`
     (`space_id, id, data`). One call for the whole overview, newest weeks only (the overview asks
     for two weeks back), at most 1000 rows. Trainer role and client membership are checked in the
     join, every call; deleted check-ins are left out.
   - leaving, removal and account deletion already delete the whole `body_shares` row: every flag
     goes, so the trainer loses access at once. The check-ins stay in the client's account.
   - grants: the three new functions join the grant loop.
3. `delete_account` already deletes the account's `account_records`.
note replies and the notes lock (slice 4):
4. `records_kind_check`: add `'noteReplies'`. Not in the client allow-list, so a client pushing one
   is refused whole (like any trainer kind).
5. a trainer's `exerciseNotes` row in a client space (role `trainer`, space not personal) is
   **refused per row** (`update pg_temp.incoming i set refused = 'only your client writes their
   workout notes' where i.refused is null and i.kind = 'exerciseNotes'` with that role check), so
   the rest of the push lands (phase 19 rule). In their personal space the owner (role `trainer`)
   writes notes as ever. A test lists this against `TRAINER_UNWRITABLE`.
- RLS: no new policies. `noteReplies` are read through "members read records"; check-ins only
  through the security-definer functions above (the owner reads their own rows directly).
- bulk assign (slice 1): **many pushes, no new RPC.** Each client's copy has its own ids and state
  writes, big programs already need several 400-row pushes (`ASSIGN_BATCH`), and `push_records`
  serializes per space anyway; an RPC would duplicate its validation for no atomicity gain. Program
  record last (as now) keeps a cut-off copy invisible.
- every new update/delete has a `where` (Supabase pg-safeupdate; phase 19).

## domain logic
`src/domain/clients.ts` (pure, tested in `clients.test.ts`):
- extend `ClientRecords` with `checkIns: CheckIn[]`, `notes: ExerciseNote[]`, `replies: NoteReply[]`
  and `ClientSummary` with `lastWeek?: { planned: number; done: number }`, `checkIn?: { c: CheckIn;
  thisWeek: boolean }`, `flags: ClientFlag[]` (notes to answer is a flag, `{ kind: 'notes'; count }`, so it
  gets the pill, the aria text and the needs-attention sort like the others).
- `type ClientFlag = { kind: 'missed'; missed: number; planned: number } | { kind: 'ending';
  type: ProgramType; name: string; weeksLeft: number } | { kind: 'stalled'; exercises: string[] }`.
- `plannedDays(r, program): Day[]` — the program's live days with ≥1 live, not swapped-out
  exercise (`deletedAt`/`replacedById` unset).
- `lastWeekAdherence(r, now)` — last *complete* Sun–Sat week (trainer local time, the same
  `startOfWeek` the bars use, so bars and flags agree). For each current program (`activeOf`)
  — never the hidden one-off program (`isOneOffs`, `domain/oneOff.ts`), which isn't a plan —
  whose state dates from before that week began (`stateAt < weekStart`, or 0 for legacy):
  planned = `plannedDays.length`; done = distinct `(dayId, week)` pairs of its training dated in
  that week, capped at planned. Needs `programId`/`dayId` on `Done` (`src/domain/calendar.ts`,
  `trainingByDay`: add both fields). Sum over programs. Flag `missed` when planned − done ≥
  `MISSED_DAYS` (= 2, owner's call: one missed day is normal life, not something to chase).
  - example: "strength a/b/c" current since Nov 1; Nov 29–Dec 5: A Mon, B Wed, A again Fri →
    pairs {A·w4, B·w4} → 2/3, 1 missed → no flag. Only A Mon → 1/3 → "missed 2 days last week".
    Finished w3's C Sun and w4's A, B → 3/3. One-off workouts that week count for nothing.
  - time zones: buckets are the trainer's local days (as `summarizeClient` already does). A client
    3 h behind finishing Sat 22:00 lands in the trainer's Sunday: a false "missed" for that week
    at most. Accepted; noted in the card's aria text as "by your time".
- `endingSoon(r)` — for each lineup with no `next` (`lineup`, `programState.ts`; the one-off
  program never has a lineup of its own, and is skipped all the same): lastWeek = max
  `week` of that program's live logs in the read window (overview reads 5 weeks); weeksLeft =
  `program.weeks − lastWeek`; flag when `lastWeek > 0 && weeksLeft <= ENDING_WEEKS` (= 1).
  Example: 8 weeks, logs to week 7 → "ends in 1 week"; week 8 → "in its last week"; week 6 → none.
  Why not `currentWeek` (`progress.ts`): it needs every set plan of every client, too heavy for
  the overview (`spaceRecords` caps at 5000 rows).
- `latestCheckIn(checkIns, now)` — this week's (`weekStartKey(now)` equal), else last week's, else
  none. `checkIns` come from `shared_check_ins` (undefined: the client doesn't share them).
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
- `clientOverview`: add `'exerciseNotes', 'noteReplies'` to the `recent` read (since 5 weeks), no
  extra round trip per client; plus one `shared_check_ins` call for every client at once,
  grouped by space. A failed check-in read leaves the cards without check-ins, nothing else.
- `setCheckInShare(on)` (client, shown space), `checkInShares` in sync status (from
  `my_check_in_shares`, refreshed with `bodyShares`).
- `assignProgram` → returns `{ ok: ID[]; failed: { space: ID; error: string }[]; promoted: ID[] }`,
  4 clients at a time (like `clientOverview`), never throws for one client's failure.

## files to touch
- `src/domain/types.ts` — `CheckIn`, `NoteReply`, `Rating`, `Program.tags`.
- `src/domain/kinds.ts` — `checkIns` (account), `noteReplies` (space), `trainerWritable`,
  `TRAINER_UNWRITABLE`, tags check.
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
- `src/sync/runner.ts` — overview reads, assign results, check-in sharing.
- `src/sync/assign.ts` — assigning to several clients, testable against the real schema.
- `src/sync/supabase.ts`, `src/sync/status.ts` — check-in share calls, `checkInShares`.
- `supabase/schema.sql` — kinds, `body_shares` flags and check-in share functions, the trainer's
  `exerciseNotes` refusal.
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
sync (PGlite, real schema, ADR 0001) in `schema.test.ts` / `account.test.ts` / `assign.test.ts`:
- `checkIns` round-trip through the account records; a trainer sees none until the client ticks
  "share", then only that trainer's clients' (not another trainer's); turning it off, leaving and
  removal end it while the client keeps every check-in; turning body weight off keeps check-ins
  shared and the other way round; an old app's `set_body_share` touches only `weight`;
  `shared_check_ins` called by a client or an individual returns nothing of anyone else's.
- client `noteReplies` refused (whole push, as other trainer kinds); trainer `exerciseNotes` in a
  client space refused per row while the rest of the push lands, but fine in their personal space;
  `TRAINER_UNWRITABLE` matches the SQL.
- assign to 3 spaces where one is no longer the trainer's: two land, one reported failed.
e2e (playwright, 390×844, `e2e/fake-supabase.ts`):
- `trainer.spec.ts`: trainer tags a program, filters by it, assigns to two clients ("all clients");
  client checks in; trainer's overview shows the check-in and "2/3"-style adherence; client
  writes a note, trainer replies from the exercise page, client sees "coach:" in the logger.
- extend `assign.spec.ts`: a failed client stays picked with "retry".

## privacy & security
- privacy policy (`src/legal/privacy.html`): "What we store" adds weekly check-ins (sleep,
  soreness and energy ratings, free text) and trainers' replies to workout notes; "Who can see it":
  check-ins are private to your account unless you tick "share my check-ins" for a trainer, per
  trainer, off by default; it stops when you untick it, leave, or are removed; "Keeping and
  deleting": check-ins stay in your account (also after leaving a trainer) until you delete them
  or your account. Ratings about soreness/sleep may count as health data (GDPR art. 9): explicit
  opt-in per trainer, like body weight.
- threats: a trainer forging a client's check-in (account records: only their owner pushes them);
  a trainer reading check-ins without consent or after the client leaves (`shared_check_ins`
  checks the trainer role, client membership and the `check_ins` flag on every call; leave/remove
  delete the row); an old consent widening (existing `body_shares` rows get `check_ins = false`);
  a client forging a reply (not client-writable); a trainer rewriting a client's workout note
  (refused per row, slice 4); tags leaking private labels to clients (stripped in
  `copyForAssigning`, tested); free text rendered as text by React, never HTML; size caps on both
  sides.

## open questions
1. trainer comments worth it, or do exercise notes cover it? **recommend: keep, minimal** — notes
   (phase 17) carry cues (`Exercise.notes`) and the lifter's side; the missing piece is the
   trainer answering a specific week. One `noteReplies` record per exercise + week, trainer-only,
   no threads; the client answers by editing their note. Revisit threads only if asked.
2. folders or tags? **recommend tags** (a program can be "beginner" and "hypertrophy"); a folder
   is just one tag.
3. check-ins in the client space or as account records shared opt-in like body weight?
   first draft recommended the client space. **decided: account records**, shared opt-in per
   trainer like body weight. The share rides on the existing `body_shares` row with a per-data
   flag (`weight`, `check_ins`; phase 22 adds `measurements` the same way) instead of a table per
   kind of data: one row per client-and-trainer, one place that leaving and removal clear. The
   overview reads every client's shared check-ins in one call (`shared_check_ins`).
4. stop trainers writing `exerciseNotes`? first draft said later. **decided: now**, refused per
   row by the server; trainers answer through `noteReplies`. A trainer logging a session for a
   client in person on their own phone still logs every set; what they'd note goes in a reply.
5. "missed" threshold: any missed day, or ≥ 2? **decided: 2 or more** missed days in the last
   complete week, for programs current all that week (never the one-off program).
6. keep check-ins after a client leaves? **decided: the client keeps them** (they're the
   client's account records); the trainer loses access at once.
also decided: replies (1) yes, minimal, as recommended; tags (2), as recommended.

## suggested slices
1. **library tags + bulk assign results** — `Program.tags`, chips, TagSheet, strip on assign,
   "all clients", per-client results and retry. No schema change.
2. **overview flags (missed, ending)** — `Done` ids, adherence, ending soon, needs-attention sort,
   wide grid, `stalled` slot ready for phase 21. No schema change.
3. **weekly check-ins** — account kind, Dexie version 8, SQL (account kind, `body_shares` flags,
   `set_check_in_share`, `my_check_in_shares`, `shared_check_ins`), client card + sheet with the
   share checkbox, account tab line, overview line, privacy policy.
4. **note replies + notes lock** — kind, Dexie version 9, SQL kind and the trainer's
   `exerciseNotes` refusal, reply box on the exercise page and in the logger, "coach:" in the
   logger and last-time line, "notes to answer" on the overview, program export.
5. **stalled flag** (after phase 21) — pass `stalledLifts` into `flagsFor`; one e2e assertion.
