# phase 37: coach-client messaging

## why phase 23 said no, and what changes
Phase 23 (`docs/specs/phase-23-trainer-workflow.md`) gave trainers **one reply per workout note**
(`noteReplies`, one record per exercise + week, `noteReplyIdFor`) and listed "chat or
multi-message threads, read receipts" and push notifications as non-goals. The reasons, as they
stand in that spec and in the code:
- **the note is the conversation's anchor.** A reply is about one exercise in one week, so it
  shows where the client will read it: under their note in the logger and in the "last time"
  line (`WorkoutNote`, `CoachLine` in `src/ui/notes.tsx`). A chat would pull that feedback away
  from the lift it's about.
- **it fit the sync model for free.** A reply is a slot record (fixed id, one per exercise and
  week), last-write-wins like every record (`src/sync/replicator.ts`), so two phones never make
  two replies and no ordering, delivery or read state is needed.
- **it keeps words attached to programs.** Every space record belongs to one program
  (`programOf`, `src/domain/kinds.ts`; GLOSSARY "record kind"), so backups, program export and
  deleted-program hiding all handle replies without special cases.
- **no real-time expectations.** A PWA with sync every few minutes (`PERIODIC_MS`,
  `src/sync/runner.ts:27`) and no push can't make a chat feel like one; read receipts add
  pressure on both sides for little coaching value.

Nothing in this phase undoes that. Note replies stay exactly as they are: the answer to a
specific week's note. Messaging adds **one plain-text conversation per client space** for
everything that isn't about one lift in one week ("can we move Thursday?", "knee is sore, what
should I skip?", "great week!"). Owners of Trainerize/TrueCoach-style coaching expect it; today
those conversations go to SMS or WhatsApp and the app loses the context.

## goal
A trainer and each of their clients can send each other short text messages inside the client's
space, offline-first like everything else, with an unread count on the clients overview for the
trainer and on the workout tab for the client. No read receipts, no typing indicators, no
attachments, no group chats. The conversation ends when the coaching relationship ends.

## scope
in:
- `messages`: a new **space record** kind in the client's space; both roles write, each only
  their own messages. Text only, ≤ 2000 characters.
- an optional "about" link on a message to an exercise + week ("message about this" from the
  exercise page), shown as a chip that opens that exercise.
- `messageReads`: a new **account record** kind, one per space: how far *I* have read. Private
  to its owner, so it drives my own badges and never becomes a read receipt.
- a messages screen inside a client space (both roles), an unread dot on the workout tab header,
  an "n unread" line and pill on each clients overview card, unread in "needs attention".
- one server call for every client's unread count at once (`unread_messages`), like
  `shared_check_ins`.
- server rules in `push_records`: role-stamped author, author-only changes, delete = blank, a
  server send time, per-push and per-day caps.
- leaving / removal blanks the conversation; account deletion already blanks the leaver's rows.
- faster sync while the messages screen is open.
- backup (phase 24) carries messages automatically; program export excludes them with a reason.
- privacy policy: messages, who sees them, how long they're kept.

out (non-goals):
- read receipts, "seen", typing indicators, online presence.
- attachments: photos, video, voice, files (photos ride on phase 32/38 if ever; see open
  question 3). Links are plain text, never previewed.
- editing a sent message (delete and resend instead).
- group chats, broadcast to all clients, scheduled or automatic messages (listed under
  "possible in the future" in `workouts-plan.md`), message templates.
- messaging between individuals, or between a client and a trainer they don't belong to.
- operator moderation or content scanning (see "moderation" below).
- push notifications themselves: phase 35 (`docs/specs/phase-35-push-notifications.md`); this
  spec only says what a message push carries.
- real-time transport (websockets / Supabase Realtime) in v1 (open question 5).
- search, reactions, pinning, threads within the conversation.

## user stories
- as a client, I tap the speech bubble on the workout tab, type "can't make Thursday, do Friday
  instead?" and send it, even underground at the gym; it goes when I'm back online.
- as a client, I see a dot on the bubble when my trainer wrote, and it goes once I've read it, on
  every phone I use.
- as a trainer, the clients overview tells me "2 unread messages" on Sam's card, and "needs
  attention" puts Sam near the top.
- as a trainer, I open Sam's space, open messages, and answer; on the exercise page I tap
  "message about this" so my message links to Sam's week 3 squat.
- as either, I delete a message I sent by mistake; the other side sees "message deleted".
- as a client, when I leave my trainer, the conversation goes for both of us; before that I can
  save it in a backup.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-raised`,
`bg-panel`, `text-miss` …) so the themes and high contrast keep working. Messaging never appears
on the logger: a set stays ≤ 2 taps and nothing pops up mid-workout.

**workout tab** (`src/ui/screens/Today.tsx`, header `right` slot)
- when the shown space is a client space (`sp.role === 'client'`, or `useCoaching()` for the
  trainer, `src/ui/notes.tsx`) and has joined (`members ≥ 2`): a 44px ghost button "💬"
  (`aria-label="messages, 2 unread"`), with a small `bg-ink` dot when unread > 0. Hidden in
  personal spaces and for individuals.
- no banner, no toast on a new message (the dot is enough; push is phase 35).

**messages screen** (new `src/ui/screens/Messages.tsx`, route `{ name: 'messages' }`)
- `Header` title: the other side's name ("your trainer" for a client, as phase 24's
  `sectionLabel` avoids emails; the space name for the trainer), back to today.
- list, newest at the bottom, `role="log"` `aria-live="polite"`; scrolled to the end on open.
  Day separators ("today", "Mon Dec 7"). Own messages right-aligned on `bg-raised`, the other's
  left on `bg-panel border-line`. Text `whitespace-pre-wrap`, rendered as text (React), never
  HTML, no linkify (open question 4).
- under each own message, `text-xs text-dim`: "sending…" while dirty, nothing once sent, "not
  sent: {reason} · retry" when the server refused it (`REFUSED_PREFIX` list, replicator). Time
  ("9:41") on the last message of a run.
- an "about" chip above the text: "squat · week 3" (`border-line`, 44px tall); tap →
  `ExerciseDetail` for that exercise and week. If the exercise or program is gone: "a deleted
  exercise", not tappable.
- deleted: "message deleted" in `text-dim italic`, no time, no actions.
- long-press (or the "⋯" 44px button on own messages, for keyboard and screen readers) →
  `BottomSheet`: "copy", "delete" (own only). Delete asks once in the sheet, "delete for both
  of you?", and has no undo: the server blanks the text on the next push, so an undo couldn't
  bring it back once synced (open question 9).
- composer pinned above the bottom nav: a textarea (1–5 rows, grows), `maxLength={LIMITS.message}`,
  placeholder "message {name}", a 48px "send" button, disabled when blank. Enter is a newline on
  touch; Ctrl/⌘+Enter sends with a keyboard. A counter appears from 1800 characters.
- empty: "no messages yet. this is between you and {name}." Offline: a line under the composer,
  "offline: messages send when you're back."
- the client hasn't joined yet (trainer): composer disabled, "Sam hasn't joined yet".
- opening the screen (and each new message while it's open and visible) moves my read marker to
  the newest message from the other side.
- while open and visible, sync runs every 15 s instead of every 5 min (`syncNow`, ADR 0003: the
  runner owns the loop; the screen only asks for a faster period).

**clients overview** (`src/ui/screens/Clients.tsx`)
- per card, after the check-in line: "2 unread messages" (`font-semibold`), else nothing. The
  count only, never message text (open question 7), so a glance at the overview in front of
  another client shows nobody's words.
- flags gain `{ kind: 'messages'; count }` (`ClientFlag`, `src/domain/clients.ts`), so the pill,
  the card's `aria-label` and `sortNeedsAttention` pick it up like "notes to answer".
- the card stays one button. With unread messages it opens the space straight to messages;
  otherwise the workout tab, as now (open question 8).

**exercise detail** (`src/ui/screens/ExerciseDetail.tsx`)
- in a client space, under the workout note / reply (`WorkoutNote`): a text button "message
  about this" → messages screen with the composer prefilled with an about chip (removable ×)
  for this exercise and the selected week. Both roles.

**account / leaving** (`src/ui/screens/Sync.tsx`)
- the "leave trainer" confirm (client) and "remove client" confirm (trainer) add: "your messages
  with {name} are deleted for both of you. make a backup first to keep a copy." with a "make a
  backup" link (phase 24).

## data model
`src/domain/types.ts`
```ts
/** A message in a client space's conversation. Written by one side only, never edited. */
interface Message extends BaseRecord {
  /** Which side wrote it. The server refuses a row whose `from` isn't the pusher's role. */
  from: 'trainer' | 'client';
  /** Plain text, trimmed, 1–LIMITS.message characters. Blanked (absent) once deleted. */
  text?: string;
  /** Server time it was first stored (epoch ms), stamped by push_records; unset until sent. */
  sentAt?: number;
  /** Optional link to what it's about. Not `programId`: a message isn't part of a program. */
  aboutProgramId?: ID;
  aboutExerciseId?: ID;
  aboutWeek?: number;
}
/** How far this account has read one space's conversation (account record, id `read-${spaceId}`). */
interface MessageRead extends BaseRecord { spaceId: ID; readTo: number /* sentAt of the newest message read */ }
```
- ids: messages get fresh ids (`newId`), not slots: two messages are two records. `messageReadIdFor
  = (space) => \`read-${space}\`` in `src/domain/ids.ts` (fixed, so my phones update one record).
- `src/domain/checks.ts`: `LIMITS.message = 2000`.
- ordering: by `sentAt ?? createdAt`, then `id`. `sentAt` is the server's clock, so two phones
  with skewed clocks still agree once synced; an unsent message sorts by its own `createdAt` at
  the end, where it was typed.

`src/domain/kinds.ts`
- `messages: space<Message>({ role: 'conversation', refs: { aboutExerciseId: 'exercises',
  aboutProgramId: 'programs' }, clientWritable: true, noun: 'a message', check })` where check =
  `oneOf(from, ['trainer','client']) && str(text, LIMITS.message) && text.trim() !== '' &&
  opt(sentAt, num) && opt(aboutProgramId, id) && opt(aboutExerciseId, id) && opt(aboutWeek, week)
  && (all three about fields set, or none)`. A deleted message skips the check
  (`src/domain/validate.ts:15`), so a blanked one (no text) passes.
- **a new `KindRole`, `'conversation'`**: space records that aren't about a program.
  `programOf` returns `undefined` for them (it reads `programId`, which a message doesn't have),
  so the "every space record belongs to one program" rule in the header comment and GLOSSARY
  becomes "every space record but a conversation's". Where `programOf` is used, undefined is
  already handled: `changedPrograms` (`src/sync/engine.ts`, nothing to regenerate),
  `clientTraining` / restore plan (`src/domain/backup.ts`), and messages aren't `structure` or
  `log`, so they're in neither `STRUCTURE_KINDS` nor `TRAINED_KINDS` (a message doesn't make a
  program "trained" or the client "active").
- `trainerWritable` stays default (the trainer writes their own messages).
- `messageReads: account<MessageRead>({ noun: 'a read marker', check: id(spaceId) &&
  num(readTo, 0) })`.

why a space record and not the alternatives:
- **account records** are their owner's alone (`"owners read their records"`, schema.sql ~line
  438); the other side could only read them through a share function per call, and the trainer
  could never write into the client's. A conversation has two writers.
- **a separate table with its own RPCs** (outside `records`) would give real append-only rows,
  but needs a second replicator, cursor, offline outbox, backup path and deletion path. Space
  records already give offline sending (dirty rows), pull by rev, refusals, backups, account
  deletion blanking and `delete_space` cascade.
- **threads on each workout note** (multiple `noteReplies`): breaks the slot id that keeps two
  phones from making two replies, and still leaves non-lift conversations nowhere.
- cost: last-write-wins per record is fine because only the author ever changes a message (the
  server enforces it), and the only change is deletion.

Dexie (`src/db/db.ts`, at version 9): version 10 adds `messages: 'id, sentAt, updatedAt, dirty'`
and `messageReads: 'id, spaceId, updatedAt, dirty'`. Undo, tx, sync and backups take kinds from
the registry; the pull cursor stores its kinds, so the new kinds catch up with no reset
(`engine.test.ts`'s `OLD_KINDS` pattern).

writes (`src/db/messages.ts`, new):
- `sendMessage(text, about?)`: trims, refuses blank or too long, `from` = the shown space's role,
  dirty. Not wrapped in undo (deleting is the way back).
- `deleteMessage(id)`: own only; sets `deletedAt` and drops `text` and the about fields.
- `markRead(spaceId, readTo)`: only ever moves forward (`max`), so an old phone can't un-read.
- `unreadIn(spaceId)`: live messages from the other side with `sentAt > readTo`; unsent own
  messages never count.

program export (`src/domain/programImport.ts`): `NOT_EXPORTED.messages = 'a conversation isn't
part of a program'` (the test that every space kind is exported or excluded, PR #79, asks for
it). A copied or assigned program (`copyForAssigning`) never carries messages: it copies program
records only.

## server (supabase/schema.sql)
1. `records_kind_check` (line ~66): add `'messages'`. `account_records_kind_check` (line ~420)
   and `push_account_records`' list: add `'messageReads'`. `schema.test.ts` compares both with
   `RECORD_KINDS` / `ACCOUNT_KINDS`.
2. client allow-list in `push_records` (~line 886): add `'messages'`.
3. per-row rules in `push_records`, after the generic shape/size checks (~line 914) and like the
   `exerciseNotes` refusal (~line 948), each `refused` on its own so the rest of the push lands,
   each update with a `where`:
   - not a client space (`spaces.personal`): `'messages are between a trainer and a client'`.
   - fewer than two members: `'your client hasn't joined yet'`.
   - `data->>'from' is distinct from v_role`: `'invalid'`.
   - an existing row with `created_by is distinct from auth.uid()`: `'only its author can change
     a message'` (`created_by` is set on insert and never updated, ~line 976).
   - an existing row whose stored copy is deleted: keep the stored copy (sent back), so a
     deletion can't be undone by an old phone after the undo window.
   - a change to an existing live row other than deleting it: keep the stored copy (no edits).
   - a deletion: data becomes `jsonb_strip_nulls(jsonb_build_object('id', …, 'from', …,
     'sentAt', stored sentAt, 'createdAt', …, 'updatedAt', …, 'deletedAt', …))`: the text never
     stays on the server.
   - a new row: `sentAt` = `v_now` set into data (the phone gets the stored copy back, since
     `r.data <> i.sent`, and adopts it).
   - caps on new rows: more than 30 messages in one push → the extras refused `'too many
     messages at once'`; more than 300 from this author in this space with `sentAt > v_now −
     86400000` → `'daily message limit reached'`; more than 20,000 live messages in the space →
     `'this conversation is full'`. All well under the space's 100,000-record limit (~line 929),
     which still applies.
   - `octet_length` stays the generic 100 KB; a 2000-character message is far below it, so the
     length check lives in `isValidRecord` on every pull plus a server check `length(data->>'text')
     <= 2000` → `'too large'`.
4. new `unread_messages()` (security definer, `set search_path = ''`, granted like the others in
   the grant loop ~line 1005): for each non-personal space the caller is a member of, `space_id`,
   `unread` = count of live `messages` rows with `data->>'from'` ≠ the caller's role and
   `(data->>'sentAt')::bigint` > the caller's `messageReads` row for that space (`account_records`
   where `user_id = auth.uid() and kind = 'messageReads' and data->>'spaceId' = space_id`, else
   0), capped at 99; and `last_at`, the newest such `sentAt`. One call for the whole overview and
   for a client's space switcher. Uses the `(space_id, kind, id)` primary key; add `create index
   if not exists records_messages on public.records (space_id, ((data->>'sentAt')::bigint)) where
   kind = 'messages'` if it's slow with many clients.
5. **leaving and removal end the conversation.** `leave_space` (~line 330) and `remove_client`
   (~line 310) blank every `messages` row of the space to a deletion marker (same shape as
   `delete_account`'s blanking, ~line 380: ids, `from`, `sentAt`, `deletedAt`, a fresh `rev`
   under the space's advisory lock), so the trainer's phones drop them on the next pull and a
   later client of a reused space (remove_client keeps the space and issues a new invite code)
   never reads the previous client's messages. The leaver's `messageReads` row for the space is
   deleted too. `delete_space` already cascades.
6. `delete_account` (~line 366): a client's messages are blanked by the existing `created_by`
   loop; their `messageReads` go with `account_records`. A trainer's spaces are deleted whole.
7. RLS: no new policies. Messages are read through "members read records" (~line 130), so only
   the space's two members ever read them.

Re-run the file before deploying (idempotent as today). Old apps: their `isValidRecord` doesn't
know `messages` and skips the rows (pull filters by the kinds they ask for anyway), so an old
phone simply shows no messages. The update toast covers it.

## sync and runner
- messages sync with the shown space like any space record: no change to `replicate`.
- `src/sync/runner.ts`: `setFastSync(on: boolean)`: while on and visible, the periodic run is
  every 15 s (`FAST_MS`) instead of `PERIODIC_MS`; the messages screen turns it on and off. A
  sync already pulls by rev, so an idle 15 s pull is one small request.
- `src/sync/trainerView.ts`: `overview` makes one `unread_messages` call next to
  `checkInsBySpace` and adds `unread` to each `ClientOverview`; a failed call leaves cards
  without counts, nothing else.
- a client who belongs to two trainers sees each other space's unread count in the space
  switcher (same call); the dot on the workout tab is the shown space's, computed on the phone.
- offline: sending writes the record dirty; the replicator pushes it on the next run. Refusals
  show on the message ("not sent: daily message limit reached"); editing isn't possible, so
  "retry" re-marks it dirty and "delete" drops it locally.
- switching spaces clears messages with the space's records (`clearSpace`,
  `src/sync/spaceLifecycle.ts:56`); an unsent message in a space you switch away from is pushed
  first (the runner syncs before a switch, as for sets).

## notifications (phase 35)
When phase 35 lands, a new message is its first server-triggered push: an `after insert` on
`records` where `kind = 'messages'` (or a check in `push_records`) queues a push to the other
member's subscriptions. The payload carries **no message text and no name**: "new message from
your trainer" / "new message from a client", opening the messages screen of that space. Quiet
hours, opt-in and per-type switches are phase 35's. Until then the dot and overview count are
the only signal; the spec says so in the empty state ("you'll see a dot here when they reply").

## moderation and deletion
- each side deletes their own messages, any time; the text leaves the server at once (blanked
  by `push_records`), and the other side sees "message deleted" after their next sync.
- neither side deletes the other's messages, and nobody edits.
- there's no operator moderation and no content scanning: the conversation is private between
  two people who already chose each other. Abuse is handled by ending the relationship (client
  leaves, trainer removes), which deletes the conversation for both, and by the contact address
  in the privacy policy for anything else. The server's caps stop floods.
- no blocking feature: leaving is the block.

## retention
- kept while both stay in the space; no automatic expiry in v1 (open question 6).
- ended by: leave, removal, `delete_space`, the trainer deleting their account; a client
  deleting their account blanks only their own messages (the trainer's remain in the trainer's
  space until the space is deleted, but the client is no longer a member to read them).
- backups (phase 24): the trainer's backup has the whole space, messages included; a client's
  section keeps every non-structure kind (`clientTraining`, `src/domain/backup.ts`), so it
  includes both sides' messages. Restoring `asClient` must not push the trainer's messages:
  `clientMayPush` returns `row.from === 'client'` for `messages` (the trainer's are counted as
  "your trainer's"). A restore after a leave can't revive the conversation (that space is no
  longer the client's). `messageReads` are account records and restore like any.

## domain logic
`src/domain/messages.ts` (new, pure):
- `sortMessages(ms)`: by `sentAt ?? createdAt`, then id.
- `unreadCount(ms, me: 'trainer' | 'client', readTo)`: live, `from !== me`, `sentAt > readTo`.
- `newestFromOther(ms, me)`: the `sentAt` to mark read.
- `dayGroups(ms, now)`: for separators, local days.
- `cleanMessage(s)`: trim, collapse 3+ blank lines to 2, `undefined` when blank or over the limit.
`src/domain/clients.ts`: `ClientFlag` gains `{ kind: 'messages'; count: number }`; `flagsFor`
takes `unread?: number`; `flagText` → "2 unread messages".

## files to touch
- `src/domain/types.ts`: `Message`, `MessageRead`.
- `src/domain/kinds.ts`: `messages` (space, role `conversation`), `messageReads` (account);
  `KindRole` adds `conversation`; header comment on the program rule.
- `src/domain/checks.ts`: `LIMITS.message`. `src/domain/ids.ts`: `messageReadIdFor`.
- `src/domain/messages.ts` (+ test): ordering, unread, cleaning.
- `src/domain/clients.ts` (+ test): messages flag.
- `src/domain/programImport.ts`: `NOT_EXPORTED.messages`.
- `src/domain/backup.ts` (+ test): `clientMayPush` for messages.
- `src/db/db.ts`: Dexie version 10. `src/db/messages.ts` (+ test): send, delete, mark read, unread.
- `src/sync/runner.ts`: fast sync. `src/sync/trainerView.ts`, `src/sync/supabase.ts`,
  `src/sync/spaceServer.ts`: `unread_messages`.
- `supabase/schema.sql`: kinds, allow-list, message rules, `unread_messages`, leave/remove blanking.
- `src/ui/screens/Messages.tsx` (new), router entry; `src/ui/screens/Today.tsx` (button + dot);
  `src/ui/screens/Clients.tsx` (count, flag); `src/ui/screens/ExerciseDetail.tsx` ("message about
  this"); `src/ui/screens/Sync.tsx` (leave/remove wording); space switcher (unread counts).
- `src/legal/privacy.html`: messages.
- `e2e/messages.spec.ts`.

## edge cases
- trainer logging a session for the client in person on their own phone: messages are unaffected
  (they're the trainer's own, `from: 'trainer'`).
- the trainer's personal space, an individual's space: no messages button; the server refuses
  any message pushed there.
- a client of two trainers: two separate conversations, one per space; read markers per space.
- two phones of one person read at different times: `markRead` takes the max, so the dot clears
  everywhere once either has read.
- clock skew: ordering uses `sentAt` (server); an unsent message sorts by its own clock until it's
  sent, then moves into place.
- a message pushed to a space the client just left: refused ("not a member", the whole push
  throws as today); the phone has cleared that space anyway.
- the about-exercise is deleted: the chip reads "a deleted exercise", not tappable. Swapped
  (`replacedById`): the chip opens the original, which `ExerciseDetail` already shows as swapped
  out, not the replacement.
- the about-program is deleted (trash): chip still shows the exercise name from the phone's
  copy; tapping opens the restore hint as elsewhere. The message itself is not hidden (it isn't
  program-bound).
- 20,000-message cap reached: new messages refused with "this conversation is full"; the owner
  may raise it or add expiry (open question 6).
- someone pastes 5000 characters: the textarea stops at 2000 (`maxLength`); the server and
  `isValidRecord` agree.
- an old phone re-sending the text of a message deleted elsewhere: the server keeps the stored
  deleted copy (rule 3) and sends it back, so a deletion sticks.
- a refused message's "retry" while still over the daily limit: refused again, same reason.

## tests
unit (vitest):
- `messages.test.ts`: ordering with/without `sentAt` and skewed `createdAt`; unread excludes my
  own, deleted and unsent; `cleanMessage` trims, collapses blank lines, refuses blank and 2001.
- `kinds.test.ts` / `validate.test.ts`: valid message; refuses bad `from`, blank or long text,
  partial about fields; a deleted message with no text passes; `messageReads` check;
  `messages` is neither structure nor trained (`TRAINED_KINDS` unchanged).
- `clients.test.ts`: messages flag text, sort with it.
- `db/messages.test.ts`: send writes dirty with the shown role; delete blanks text; `markRead`
  never moves back; `unreadIn`.
- `backup.test.ts`: a client section has both sides' messages; `asClient` restore plans only
  the client's; program export lists `messages` in `NOT_EXPORTED`.
sync (PGlite, real schema, ADR 0001) in `schema.test.ts`:
- kind constraints match the registry (existing test).
- client and trainer each send; both pull both; `sentAt` stamped by the server and adopted.
- a client pushing `from: 'trainer'` refused per row; changing the other side's message refused;
  editing own text keeps the stored copy; deleting blanks the text on the server.
- message in a personal space or before the client joined: refused.
- 31 in one push: 30 land; 301st in a day refused.
- `unread_messages`: counts per space for the trainer and the client; respects each one's
  `messageReads`; another trainer's spaces never appear; a non-member gets nothing.
- `leave_space` and `remove_client` blank every message and delete the leaver's read marker;
  a new client joining the reused space pulls only deletion markers.
- `delete_account` of a client blanks their messages and leaves the trainer's.
e2e (playwright, 390×844, `e2e/fake-supabase.ts`):
- `messages.spec.ts`: two contexts (trainer, client). Client goes offline, sends a message,
  sees "sending…", goes online → sent. Trainer's overview shows "1 unread message" and the pill;
  opens the space → dot → messages → reads it; overview count clears after refresh. Trainer
  replies with "message about this" from an exercise; client sees the chip and opens the
  exercise from it. Client deletes a message → trainer sees "message deleted". Client leaves →
  trainer's messages screen is empty. Logging a set is still 2 taps with a message unread.

## privacy & security
- privacy policy (`src/legal/privacy.html`): "What we store" adds "messages you send your
  trainer or your clients, and when they were sent"; "Who can see it": only you and the other
  person in that trainer-client space; we don't read them or scan them; "Keeping and deleting":
  you can delete any message you sent, and it's removed from our servers at once; a
  conversation is deleted for both people when the client leaves or is removed, or when the
  trainer deletes that client or their account; deleting your account deletes the messages you
  sent. Push notifications (phase 35) never include message text. Messages may contain health
  information the users choose to write (injuries): stored like notes, readable only by the two
  members, not used for anything else.
- threats:
  - impersonation (`from` forged): the server checks `from` against the pusher's role.
  - rewriting or deleting the other side's words: author-only (`created_by`), edits kept out.
  - a later client of a reused space reading old messages: blanked on leave/removal.
  - flooding a trainer or client: per-push, per-day and per-conversation caps.
  - text injection: rendered as React text, no HTML, no link previews, no auto-linking;
    `isValidRecord` checks every pulled row.
  - read state leaking as receipts: `messageReads` are account records, readable only by their
    owner; `unread_messages` returns only the caller's counts.
  - message text in third-party push services: payload has no text (phase 35).

## glossary (proposed terms, for `GLOSSARY.md`)
- **Message**: a short text one member of a client space sends the other, trainer to client or
  client to trainer. A space record that belongs to no program (its kind's role is
  *conversation*). Only its author can delete it, nobody can edit it. Ends with the coaching
  relationship.
- **Conversation**: all the messages in one client space; one per trainer-client pair.
- **Read marker**: how far an account has read one space's conversation. An account record, so
  only its owner sees it: it makes the unread dot, never a read receipt.
- **Unread messages**: messages from the other side newer than my read marker.
- update **Record kind**: "every space record belongs to one program, except a conversation's;
  every other space record kind is program structure, training log or program state."
- distinguish from **note reply** (phase 23): a reply answers one workout note (exercise + week)
  and shows in the logger; a message is the general conversation and never shows in the logger.

## open questions
1. Ship messaging at all, given phase 23's non-goal? **Recommend yes, scoped as above**: one
   text-only conversation per client space, no receipts, no attachments; note replies stay the
   way to answer a lift. The non-goal was about threads on notes and real-time chat; this keeps
   both out.
2. Per-client conversation or threads on workout notes? **Recommend per-client conversation**
   with the optional "about" link, which gives the context of a thread without a second
   conversation model or breaking the reply's slot id.
3. Attachments? **Recommend none in v1.** Photos need storage, size and retention rules phases
   32 (progress photos) and 38 (form-check videos) are working out; if those land with trainer
   sharing, a message can later link to a shared photo/video record instead of carrying bytes.
4. Auto-link URLs? **Recommend no** (plain text, copy from the sheet). A trainer pasting a
   YouTube cue is the one real case; revisit with `rel="noopener noreferrer"` and an
   "opens outside the app" prompt if asked.
5. Real-time (Supabase Realtime on `records` for the shown space) or faster polling? **Recommend
   15 s polling while the screen is open** for v1: no new dependency, works with the existing
   rev cursor, costs one small request. Realtime is a later step if it feels slow.
6. Retention: keep forever while the relationship lasts, or expire after N months?
   **Recommend keep** (with the 20,000 cap), since leaving already ends it. An alternative is
   blanking messages older than 24 months in a scheduled job, which needs `pg_cron` the project
   doesn't use yet.
7. Show the newest unread message's text on the overview card? **Recommend count only**, so a
   trainer's screen in front of another client shows no one's words. The card's `aria-label`
   says the count too.
8. Tapping a card with unread messages: open the space's workout tab (as now) or go straight to
   messages? **Recommend straight to messages** when unread > 0, workout tab otherwise.
9. Delete with undo or with a confirm? **Recommend a confirm in the sheet** ("delete for both of
   you?") rather than the usual `withUndo` toast: the server blanks the text on the next push, so
   an undo would work only while offline and fail once synced, which is confusing.
10. Leaving ends the conversation for both (recommended above), or does the trainer keep it like
    they keep the client's logs? **Recommend end it**: messages are more personal than set logs,
    and it closes the reused-space leak. The trainer can make a backup before removing a client.
    (The same leak exists today for set logs and notes in a reused space; a separate follow-up.)
11. Should individuals (no trainer) get anything here? **Recommend no**: there's no one to
    message, and a social feature is a stated non-goal.

## suggested slices
1. **messages kind and server rules**: types, kinds (`conversation` role), Dexie version 10,
   `messages.ts` domain and db, schema.sql kinds/allow-list/rules/caps/blanking on leave and
   remove, PGlite tests, `NOT_EXPORTED`, `clientMayPush`. No UI.
2. **messages screen**: route, screen, composer, offline/refused states, delete, the workout
   tab button, fast sync, leave/remove wording, privacy policy, e2e (send/receive/delete/leave).
3. **unread**: `messageReads` account kind, `markRead`, the dot, `unread_messages`, overview
   count + flag + sort, space switcher counts, e2e (overview).
4. **about links**: "message about this" on the exercise page, the chip, deleted-target cases.
5. **push** (with phase 35): message push trigger, payload without text.
