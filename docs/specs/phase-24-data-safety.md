# phase 24: data safety

## goal
One JSON file holds everything a person owns: every **space** they're the trainer of (their
personal space and the client spaces they made), **their own training** from spaces where
they're the client (see "a client's section" below), their **account records** (body weight,
account settings, timers) and the deletion markers that keep last-write-wins honest. Restoring it
merges into the phone record by record, last write wins, like a sync. A phone that keeps data
only on itself (a build without sync) is nudged to back up after 30 days. The account screen
gets a **storage** line: last sync, records waiting, records refused, last backup.

## scope
in:
- **backup file**: a versioned envelope with one section per space plus the account records,
  keyed by **record kind** (`src/domain/kinds.ts`), so a new kind (e.g. phase 22's
  `bodyMeasurements`) is included with no change here.
- export from the server when signed in and online (every space in `my_spaces()`, a client
  space as its client section, read by rev,
  with this phone's unpushed changes laid over the **shown space**); from the phone when the
  build has no sync, or when offline (then it says it holds only the shown space).
- save through the iOS share sheet (`navigator.share({ files })`), falling back to a download.
- restore: merge one space section into the shown space (or into the phone when there's no
  sync) plus the account records, with a confirm sheet showing counts, and an undo toast.
- persist `lastSyncedAt` across launches; record `backup.lastExportAt` on this phone.
- `navigator.storage.persist()` request, and its answer on the storage line.
- the backup nudge on the workout tab.
- picking a backup in programs → "import file" points to account → restore instead of failing.
- privacy policy and README backup notes.

out (non-goals):
- automatic or scheduled backups, backups to our server or any cloud we pick.
- encryption or a passphrase on the file.
- restoring a space that isn't shown (switch to it first; open question 3), including a client
  section into your own space.
- a "replace everything with the file" mode: restore only merges (open question 2).
- CSV/xlsx of the whole account; the per-program `exportProgram`/`importProgram` and the xlsx
  import (`src/db/io.ts`, `src/import/`) stay as they are.
- phone-only settings (pull cursors, refused lists, workout in progress, library cache).

## user stories
- as a lifter on a build without sync, I'm reminded to back up after a month and save the file
  to iCloud Drive in two taps, because Safari can clear a home-screen app's storage.
- as a lifter whose phone was wiped, I pick the file and get my programs, logs, weigh-ins,
  timers and settings back.
- as a trainer, one file holds my programs and every client space I made.
- as anyone, I open account and see at a glance whether this phone is backed up and synced.
- as a lifter, restoring an old file never undoes edits I made after it (last write wins).

## ux
### account screen (`src/ui/screens/Sync.tsx`)
- **storage** line, first in the existing sync card (`Status`), one line, `text-sm text-dim`:
  `last synced today 2:14 pm · 3 waiting · 1 couldn't sync · backed up 12 days ago`. Parts
  drop out when they don't apply: no sync → `kept on this phone only · backed up never`.
  `lastSyncedAt` shows a date when not today (it's `toLocaleTimeString` only now, Sync.tsx:204).
  "couldn't sync" is `text-bad` and scrolls to the refused list already there.
- second line when `navigator.storage.persisted()` is known: `storage: kept` or
  `storage: Safari may clear it if unused`; hidden where the API is missing.
- new **backup** section below sync (shown signed in or not): two buttons, `grid-cols-2`, 44px:
  **back up** and **restore**, and one hint line saying what the file holds.
- **back up** opens a bottom sheet (one level, `BottomSheet` from `ui.tsx`):
  1. "making backup…" with progress (`space 2 of 4 · 3,100 records`) and **cancel**.
  2. then a summary (`my programs: 6 programs, 1,240 sets · Sam (client): … · 210 weigh-ins,
     4 timers`) and one **save file** button. Two steps because the share sheet needs a fresh
     tap: Safari drops the user activation while the server fetch runs.
  3. **save file** calls `navigator.share({ files: [file] })` when `navigator.canShare({ files })`
     says yes (iOS: Save to Files, AirDrop, Mail); else `downloadText` (io.ts). Cancel in the
     share sheet (`AbortError`) leaves `lastExportAt` unchanged; success or a download sets it.
  - offline while signed in: banner in the sheet, "offline: this backup has only <space> and
    what's on this phone", and the file says `source: "phone"`.
  - a space lost while the backup is made (the trainer removed the client, or another tab deleted
    it): no file, "your spaces changed while it was being made. try again." The server answers for
    it with no rows, not an error, so the list of spaces is read again at the end. Another account
    signing in meanwhile stops it too.
- **restore** opens the file picker (`<input type=file accept="application/json,.json">`, the
  same as `AddProgram`, Programs.tsx:393; iOS opens Files). Then a bottom sheet:
  - pick the section when the file has several (radio list; default the one whose id is the
    shown space, else the personal one). Sections that can't go here are listed, greyed, with
    why ("switch to Sam's space to restore it", "you're the client here").
  - counts before anything is written: `adds 40 · updates 12 · 300 already newer here ·
    deletes 2`, plus the account records' counts, and skipped ones (`5 this version can't read
    yet: update the app and restore again`).
  - **restore** writes, closes, toast `restored 52 records` with **undo** (5s, `withUndo`).
- errors are one line in the sheet, in plain words ("this isn't a workout guy backup", "this
  file is from a newer version of the app: reopen it to update, then try again", "the file is
  over 64 MB").

### workout tab (`src/ui/screens/Today.tsx`) — backup nudge
- a card at the top (above the program, below the week strip), `border-line bg-panel`:
  "back up your training — nothing has left this phone for 30 days, and Safari can clear a
  home-screen app's storage." **back up now** (opens the account back-up sheet) and **later**
  (snoozes 7 days). Never on the logger, never during a workout in progress.

### programs → import file (`src/ui/screens/Programs.tsx` `AddProgram`)
- picking a backup file: toast "that's a full backup: restore it from account → restore",
  instead of `parseExport`'s "not a workout guy export".

dark/high contrast: existing tokens only (`text-dim`, `text-bad`, `bg-panel`, `border-line`);
all text on the 390px viewport wraps, no truncation of counts.

## data model
### backup file
```json
{
  "format": "liftlog-backup",
  "version": 1,
  "exportedAt": "2026-12-07T14:02:11.000Z",
  "source": "server",
  "spaces": [
    { "id": "8b1e…", "name": "my programs", "role": "trainer", "personal": true,
      "records": { "programs": [ … ], "days": [ … ], "exercises": [ … ], "setPlans": [ … ],
                   "setLogs": [ … ], "exerciseNotes": [ … ], "workouts": [ … ], "programStates": [ … ] } }
  ],
  "account": { "bodyEntries": [ … ], "accountSettings": [ … ], "timers": [ … ] }
}
```
- `format` is new (`liftlog-backup`), apart from the program export's `liftlog`/v1 (io.ts:8).
- `records`/`account` keys are kind names; values are rows exactly as stored, `withoutSyncMark`
  (db.ts), **including** soft-deleted rows and deletion markers (`deletedAt`), so recently
  deleted programs come back as recently deleted and a deletion isn't undone by a restore.
- a phone-only file (no sync): one section, `id: null`, `name: "this phone"`, `role: "trainer"`.
- `role` is from `SpaceInfo` (`src/sync/status.ts`); no emails (a client space's
  `trainerEmail`, the account email) go in the file.
- ids, plan ids (`planIdFor`) and note ids (`exerciseNoteIdFor`) are kept as they are: a
  restore is a merge, not a copy (unlike `importProgram`, which re-ids).

### stored on the phone (`settings` table)
- `backup.lastExportAt` (epoch ms) and `backup.snoozedUntil`: **phone** scope. The nudge is
  about this phone's storage, so it must not sync as an account setting; an export made on
  another device doesn't protect this one.
- `sync.lastSyncedAt`: **account** scope (goes on sign-out), so the storage line survives a
  relaunch offline (today it's only in memory, `runner.ts:78,91`).
- every key must be listed in `SETTINGS` (`src/sync/spaceLifecycle.ts:21`): add `'backup.'` to
  `phone` and `'sync.lastSyncedAt'` to `account`; `spaceLifecycle.test.ts:187` fails otherwise.
- no Dexie version, no new record kind, no migration.

### validation on restore (`parseBackup`)
- structure: object, `format`, `version` (≤ 1, else "newer version"), `spaces` array, each with
  `records` object; `account` object.
- per known kind, each row through `isValidRecord`/`isValidAccountRecord` (validate.ts), the
  same rules as a synced record (the lesson of f71737f: no second copy of per-kind rules).
- per row also: `JSON.stringify` length ≤ the server's limit for its set (100,000 bytes space,
  10,000 account; schema.sql:847, :483) and `updatedAt ≤ now + 1h` (schema.sql:855): rows the
  server would refuse are skipped and counted, not stored to become **refused records**.
- an id twice in one kind: the file is refused (as `parseExport`).
- caps: file ≤ 64 MB (checked on `file.size` before reading), ≤ 100,000 rows per section,
  ≤ 20,000 account rows (server caps, schema.sql:857, :493).
- unknown kind keys: skipped and counted, never an error.

## server (supabase/schema.sql)
None.
- reading every space: `records` is readable by any member (`"members read records"`,
  schema.sql:130, `grant select`); `supabaseRemote(space).pull(after, limit)` (supabase.ts:176)
  already pages by rev. Use it, not `spaceRecords` (limit 5000, supabase.ts:244).
- account records: `accountRemote.pull` under `"owners read their records"` (schema.sql:433).
- which spaces: every space in `my_spaces()` (schema.sql:191): whole for `role = 'trainer'`, the
  person's own training for `role = 'client'` (open question 1, a client's section).
- restore writes go through the normal push (`push_records` / `push_account_records`), so role,
  size, future-date and row caps are enforced as for any edit.
- cost: a trainer with many clients pulls every client space; egress, not a schema matter.

## domain logic
new `src/domain/backup.ts` (pure, no I/O):
- `BACKUP_FORMAT = 'liftlog-backup'`, `BACKUP_VERSION = 1`, types `Backup`, `BackupSpace`,
  `KindRows<K> = Partial<Record<K, BaseRecord[]>>`.
- `buildBackup(input: { source: 'server' | 'phone'; at: number; spaces: { info: Pick<SpaceInfo,
  'id' | 'name' | 'role' | 'personal'> | null; rows: KindRows<RecordKind> }[]; account:
  KindRows<AccountKind> }): Backup` — kinds in `RECORD_KINDS`/`ACCOUNT_KINDS` order, rows by id.
- `overlay<K>(server: KindRows<K>, phone: KindRows<K> & dirty info): KindRows<K>` — a phone row
  marked dirty, or listed refused, replaces the server's when its `updatedAt` is ≥; otherwise
  the server's (same rule as `pull`, replicator.ts:200).
- `parseBackup(raw: unknown, now: number): { backup: Backup; skipped: SkipCounts }` — throws
  `BackupError` with the messages above. `SkipCounts = { unknownKind, invalid, tooLarge, future }`.
- `restoreTarget(section: BackupSpace, ctx: { syncOn: boolean; shown?: SpaceInfo }): { ok: true;
  asClient: boolean } | { ok: false; why: string }` — ok when there's no sync; or the shown
  space's role is trainer and (`section.id === shown.id`, or both are personal: a restore into a
  new account); or both the section and the shown space are the same space with role client
  (`asClient`: only what a client may push is planned, see a client's section). Signed in but
  not in a space yet (a new account's first minutes), a personal section restores onto the
  phone and the next sync takes it to the account's own space, as with programs made before the
  first sync.
- `planRestore(local: (kind, id) => BaseRecord | undefined, section, account): RestorePlan` —
  `RestorePlan = { put: { kind: Kind; row: BaseRecord }[]; counts: { added, updated, keptNewer,
  same, deleted } ; programs: Set<ID> }`. Per (kind, id):
  - only in file → put (added; `deleted` too if it's a deletion marker).
  - file `updatedAt` > local → put (updated; `deleted` when it newly carries `deletedAt`).
  - file `updatedAt` < local → keep (keptNewer).
  - equal `updatedAt` → keep (same). The server breaks ties by `md5(data)` (ADR 0001); the
    phone doesn't push, so both keep agreeing.
  - only on the phone → untouched: restore never deletes by absence.
- `backupNudge(s: { syncOn: boolean; lastSyncedAt?: number; lastExportAt?: number; firstDataAt?:
  number; snoozedUntil?: number; workoutInProgress: boolean; now: number }): boolean` — true when
  there's data, no workout in progress, not snoozed, and `now − max(lastExportAt, lastSyncedAt
  if syncOn, firstDataAt) ≥ 30 days`. `firstDataAt` = earliest `createdAt` on the phone.
- program states: no fix-up after a merge. Two `active` of one type read as one by `lineup()`
  (programState.ts:63, newest state wins), as after two phones edit offline.

worked examples (local → file → result):
1. program `p1` "push" updatedAt 100 → file "push day" 200 → "push day", dirty, pushed.
2. set log `l1` done 300 → file 200 (older) → kept; counted "already newer here".
3. program `p2` deleted here at 400 → file live at 200 → stays deleted (still restorable from
   recently deleted for 30 days, repo.ts:296).
4. timer `t1` live 300 → file deletion marker 500 → deleted here (counted "deletes"), undoable.
5. `w-2026-11-02` weigh-in only in the file → added; the phone's `w-2026-12-01` untouched.
6. file v1 from a newer build has `checkIns: [12 rows]` (phase 23) → skipped, "12 records this
   version can't read yet"; everything else restores.
7. file `version: 2` → refused whole: "from a newer version of the app".
8. a set log with `updatedAt` 3 days ahead → skipped (future), not stored.
9. restoring the same file twice → second time all "same", nothing written.

writes: `src/db/backup.ts` `restore(d, plan)` runs inside `undoable()` (undo.ts:73) in `tx`,
with plain `table.put` (not `syncWrite`), so the db.ts hooks mark rows dirty and sync pushes them
with their own `updatedAt`; then `regenerate(programId)` for `plan.programs`. Undo reverts as
fresh edits (undo.ts), so it reaches the server even after the 2s push.

## files to touch
- `src/domain/backup.ts` (new): format, build, overlay, parse, restoreTarget, planRestore, nudge.
- `src/domain/backup.test.ts` (new): the worked examples and every parse refusal.
- `src/db/backup.ts` (new): `phoneSnapshot(d)`, `restore(d, plan)`, `lastExport`/snooze settings, `firstDataAt`.
- `src/db/io.ts`: `shareOrDownload(name, text)` beside `downloadText`; `parseExport` names a backup file.
- `src/sync/backup.ts` (new, lazy like runner): `serverSnapshot(spaces, onProgress, signal)` via `supabaseRemote().pull` / `accountRemote.pull` loops, `isValid*` filter, overlay.
- `src/sync/backup.test.ts` (new): PGlite tests below.
- `src/sync/runner.ts`: write `sync.lastSyncedAt`; read it into status at start; export `exportAccount`.
- `src/sync/spaceLifecycle.ts`: `'backup.'` in `SETTINGS.phone`, `'sync.lastSyncedAt'` in `SETTINGS.account`.
- `src/ui/screens/Sync.tsx`: storage line, backup section, back-up and restore sheets.
- `src/ui/components/BackupNudge.tsx` (new) + `src/ui/screens/Today.tsx`: the nudge card.
- `src/ui/screens/Programs.tsx`: backup file picked in "import file" → toast to account.
- `src/main.tsx`: `navigator.storage?.persist?.()` once at start in builds without sync.
- `src/legal/privacy.html`, `README.md` (line 39): backup wording.
- `e2e/backup.spec.ts` (new); `e2e/refused.spec.ts`: assert the storage line.

## tests
unit (vitest):
- `planRestore`: examples 1–5, 9; deletion markers both ways; only-on-phone untouched.
- `parseBackup`: wrong format, newer version, duplicate id, over caps, unknown kind skipped,
  invalid row skipped (reuse `isValidRecord` fixtures from `repo.test.ts` f71737f, e.g. the
  interval metric and nameless deletion markers must pass), too large, future.
- `restoreTarget`: no sync; same id; personal→personal; client role refused; other space refused.
- `backupNudge`: 29 vs 30 days, snoozed, workout in progress, sync on and fresh, no data.
- `src/db/backup.test.ts` (fake-indexeddb as other db tests): restore marks rows dirty, keeps
  `updatedAt`, regenerates, undo reverts with fresh `updatedAt`; `phoneSnapshot` includes deleted rows.
- `spaceLifecycle.test.ts`: the new keys have a scope; sign-out drops `sync.lastSyncedAt`,
  keeps `backup.lastExportAt`.
sync (PGlite, ADR 0001, `src/sync/testServer.ts`/`testRemote.ts`):
- a trainer with a personal space, two client spaces (one with the client's logs) and account
  records: `serverSnapshot` returns all three spaces and the account; 2,500 rows in one space
  page past 1,000; a row written straight into `records` that fails `isValidRecord` is dropped.
- overlay: a dirty local edit newer than the server's is in the file; an older one isn't.
- a client's snapshot has their training from the trainer's space: logs, workouts, notes, states,
  one-offs and the structure of programs they trained in; not the trainer's untouched programs.
- restore into a new account's personal space, then sync: rows land; a row newer on the server
  wins; a too-large row never reaches the push.
e2e (playwright, 390×844, fake Supabase):
- back up: sign in as trainer, add a program and a client space, back up; stub `navigator.share`
  via `addInitScript` to capture the `File`, check it has both sections and no emails; without
  the stub, `page.waitForEvent('download')`.
- restore into a new account: sign in with a new email, restore the captured file's personal
  section, see the program on the workout tab and in a second context after sync.
- merge: back up, rename a program, restore → name stays (newer here); undo toast works.
- storage line: `refused.spec.ts` sees `1 couldn't sync` in it; reload offline still shows last sync.
- nudge: sync builds only show it on a stale sync (open question 4); set `page.clock` 31 days on.

## privacy & security
- the file is everything: programs, every logged set, notes, body weight and body fat (health
  data), timers, settings; for a trainer, their clients' logged sets and notes too. Plain JSON,
  not encrypted. It goes only where the person sends it from the share sheet; we never upload it.
- export reads only what RLS already lets the account read; restore writes only through the
  normal push, so a file can't reach a space the person can't write.
- privacy policy, "Where it's kept": add "If you make a backup, the app creates a file with all
  of your data (for trainers, your clients' programs and logged sets too) and hands it to your
  phone to save or share. It isn't encrypted, and we don't receive a copy: keep it somewhere
  private." "Keeping and deleting": "Deleting your account doesn't delete backup files you saved."
- malicious or broken files: size checked before reading; row caps; every row through the same
  validators as sync; ids length-capped (`LIMITS.id`); future timestamps refused (a far-future
  row would win every later conflict); oversized rows refused; names rendered by React (escaped);
  `JSON.parse` `__proto__` keys are own data properties, and rows are spread, never merged into
  shared objects. A crafted file can still overwrite records with "newer" ones: the confirm sheet
  shows the counts first, and undo reverts it.
- security review: export/import code, no new server surface.

## decisions (owner, 2026-12-07)
1. which spaces: every space you're the trainer of, **plus your own training from spaces where
   you're a client** (overrides the recommendation below; see a client's section).
2. restore: merge only.
3. a section for a space that isn't shown: ask to switch to it first (v1).
4. nudge: both builds without sync and signed-in phones where nothing has left the phone for 30
   days; "later" snoozes 7 days.
5. `navigator.storage.persist()`: at start in builds without sync, after each backup otherwise.
6. an e2e build without sync (a second `webServer`, on 4175: 4174 is often a hand-run preview)
   tests the nudge, in slice 4.
7. one-off workouts (the hidden `one-offs` program, PR #28) are backed up and restored like any
   program. New kinds (phase 22's `bodyMeasurements`, phase 23's `checkIns` and `noteReplies`)
   come along with no change here: the file is keyed by `src/domain/kinds.ts`.

### a client's section
A client's sets, workouts and notes live in their trainer's client space, so a backup made
only of trainer-role spaces would leave out a client's whole training history. A space where
the person is the client gets a section (`role: "client"`) with **their own training**:
- every `setLogs`, `workouts`, `exerciseNotes` and `programStates` row in it (a client space is
  one client's: everything logged there is their training, whoever typed it);
- the hidden `one-offs` program and all its rows (the client makes those);
- the structure (`programs`, `days`, `exercises`, `setPlans`) of each program they trained in,
  meaning one with a set log, workout or exercise note, so the file reads on its own: a
  log's exercise, week and goal are in it. The trainer's other programs (drafts, ones not
  started yet) stay out: they're the trainer's, and the trainer's own backup has them.
Restoring it (`asClient`) is allowed only into that same client space, shown, and plans only
what a client may push (push_records, schema.sql): `setLogs`, `workouts`, `exerciseNotes`,
`programStates`, `setPlans`, and the `one-offs` program with its days and exercises. The
trainer's structure in the section is counted as "your trainer's to change" and not written:
the server would keep its own copy (programs, exercises) or refuse it (days), and the trainer
has it. Restoring a client section into your own space ("take my training with me") is a
later step (open question 3's direct push).

## open questions (as written; see decisions above)
1. which spaces: only ones you're the trainer of, or also trainers' spaces you're a client in?
   **recommend**: trainer-role spaces only (what you own; your trainer keeps the rest).
2. restore mode: merge only, or also "replace with the file" (fresh `updatedAt`s, resurrecting
   deleted rows)? **recommend**: merge only; recently deleted covers mistakes for 30 days.
3. a section for a space that isn't shown: push it straight to that space, or ask to switch
   first? **recommend**: switch first in v1; direct push (`supabaseRemote(id).push`) later.
4. nudge: only builds without sync, or also signed-in phones whose last sync is over 30 days old?
   **recommend**: both, one rule (nothing has left the phone for 30 days).
5. "later" snooze: **recommend** 7 days.
6. call `persist()` at start (no prompt in Safari/Chrome; Firefox asks)? **recommend**: at start
   for builds without sync, and after every backup otherwise.
7. an e2e build without sync (second `webServer` on 4174) to test the nudge as the plan words
   it? **recommend**: yes, in slice 4; unit tests cover the rule until then.

## suggested slices
1. **storage line** (small): persist `sync.lastSyncedAt`, settings scopes, date-aware storage
   line with waiting/refused/backup, `persisted()` status; e2e on `refused.spec.ts`.
2. **back up**: `domain/backup.ts` build/overlay, `phoneSnapshot`, `serverSnapshot`, the two-step
   sheet, share or download, `backup.lastExportAt`; PGlite and e2e export tests; privacy text.
3. **restore**: `parseBackup`, `restoreTarget`, `planRestore`, confirm sheet, undo, the
   Programs import redirect; unit, PGlite and e2e restore tests.
4. **nudge**: `backupNudge`, the card and snooze, `persist()` at start, README; local-only e2e build.
