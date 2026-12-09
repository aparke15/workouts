# phase 38: form-check videos

## goal
Let a client show their trainer how a set actually looked. During or after a workout the client
records or picks a short clip of one exercise, trims it to the set, and sends it; it lands next to
that exercise and week, where the trainer already reads the client's workout note. The trainer
watches it and answers with the note reply they already write (phase 23, `noteReplies`). Clips
are private to the client and that space's trainer, carry no sound or location, never leave the
phone in a backup, and delete themselves after 30 days, so a free Supabase project's 1 GB holds them.

> **owner decision (non-goal).** `workouts-plan.md` lists "exercise videos" under non-goals. That
> line is read here as *demo* videos: the app hosting or linking clips that show how an exercise
> is done (phase 27 covers how-tos in text). A form check is different: user content, recorded by a
> client, seen only by their own trainer, deleted after a month. It still adds video storage,
> upload and a new kind of personal data, so it needs the owner's yes before it moves into "next"
> (open question 1), and if accepted the non-goal line should say "exercise demo videos".

## scope
in:
- clients in a trainer's space only (not personal spaces, open question 6).
- record with the phone's camera or pick from the library (`<input type="file">`), trim to ≤ 30 s,
  optionally say which set; prepared on the phone (720p, 30 fps, H.264, **no audio**, no metadata).
- one clip = one `formVideos` record (new space record kind) + one object in a private Supabase
  Storage bucket `form-videos`. Up to 3 live clips per exercise and week.
- an upload queue on the phone (local-only Dexie table), so a clip recorded offline goes when the
  phone is back online, while the app is open.
- the trainer plays it (authenticated download, not a public URL) and answers in the existing reply
  box, which now also shows when the week has a clip but no note.
- "to answer" on the clients overview counts clips as well as notes.
- expiry 30 days after upload (enforced by the server's read policy, cleaned up by the uploader's
  phone and a daily server sweep); deletion by the client at any time; deletion when the client
  leaves, is removed, the space is deleted, or the account is deleted.
- storage limits: bucket file size cap, per-client and per-day caps, and a project-wide budget
  shared with progress photos (phase 32).
- excluded from backups (phase 24) and from program exports; privacy policy update.

out (non-goals):
- exercise demo videos (see above), trainer-uploaded clips, a clip library.
- audio, captions, drawing or slow-motion/frame-step tools on the trainer's side, side-by-side compare.
- personal-space clips (self review), or keeping a clip past 30 days ("save to favourites").
- a threaded conversation per clip (phase 37 messaging may add one; here it's the one reply per
  exercise and week that already exists).
- background upload while the app is closed: iOS Safari has no Background Sync or Background
  Fetch for PWAs, so the queue runs only while the app is open.
- the trainer downloading or keeping a copy (can't be fully prevented in a browser; see privacy).
- server-side transcoding (no media workers on the free plan; everything is done on the phone).

## user stories
- as a client, after my top set of squats I tap "add a clip", film the next set with the phone's
  camera, trim it to that set and send it, without the ✓ path getting any slower.
- as a client at a gym with no signal, I send a clip anyway; it says "waiting to upload" and goes
  when I'm back on wifi with the app open.
- as a client, I see "sent · deleted Jan 8" on my clip, and can delete it before then.
- as a client, I know the clip has no sound and no location, and only my trainer sees it.
- as a trainer, my client's card says "1 clip, 2 notes to answer"; I open the exercise, watch the
  clip, and type "hips rising first, brace harder" in the reply box I already use.
- as a client, I read the trainer's reply under that week's note, and on "last time" next week.
- as a client who leaves my trainer or deletes my account, my clips are gone from the server.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-hit/10`,
`text-miss` …), so the 26 themes and high contrast keep working. Everything new hangs off the
workout note area (`src/ui/notes.tsx`), so it sits where client and trainer already talk.

**logger** (`src/ui/screens/Logger.tsx`), client in a trainer's space (`role === 'client'`)
- Under `WorkoutNote` (notes.tsx `WorkoutNote`), a "form check" row: this week's clips for the
  exercise (see clip row) and an "add a clip" button (`h-12`, camera icon + text). Not on the ✓
  path: logging a hit set stays 2 taps. Hidden when 3 live clips exist for the week, in personal
  spaces, for the trainer, and when sync isn't set up (no account: nothing to send to).
- "add a clip" opens a `BottomSheet` (one level) with two buttons and a caption:
  - **record**: `<input type="file" accept="video/*" capture="environment">`, which opens iOS's own
    camera (works in standalone PWAs; no `getUserMedia` permission dance; see technical notes).
  - **choose from library**: the same input without `capture`.
  - caption: "up to 30 s · no sound · only your trainer sees it · deleted after 30 days. Film only
    yourself."
- **trim sheet** (full height) after a file is picked:
  - `<video playsinline muted>` preview, a two-handle range under it (handles ≥ 44px), the chosen
    length "0:12" and the source length; start defaults to 0, end to min(source, 30 s). The end
    handle can't go past start + 30 s.
  - "which set?" chips 1…n for the week's sets (`aria-pressed`, optional, none preselected).
  - "send" (primary). Tapping it starts preparing; the sheet shows "preparing… 40%" with a cancel,
    and a hint "keep the app open, about 10 s". On done the sheet closes and the clip row shows.
  - a source that can't be read ("this video can't be used: try recording again") or prepared clip
    over the cap ("too long or too large: trim it shorter") shows inline, sheet stays open.
- **clip row** (one per clip, `min-h-12`, tap → player): icon, "set 3 · 0:12" (or "clip · 0:12"),
  and a state on the right:
  - `preparing 40%` · `waiting to upload` (offline, or another clip is uploading) · `uploading 60%`
  - `sent · deleted Jan 8` (`text-dim`). There's no "watched" mark: the trainer's reply under the
    note is the signal.
  - `couldn't send` in `text-miss` with "retry" and "delete"; a refusal says why on a second line
    ("your trainer's clip storage is full", "10 clips is the limit: delete one first").
- `SetRow`: no change (a clip belongs to the exercise and week; the set number is only a label).

**player sheet** (new `src/ui/formVideo.tsx`, `ClipPlayer`)
- `<video controls playsinline>` from an object URL of the downloaded blob (spinner "loading
  clip" meanwhile; "not available any more" if the download is refused or expired). The object URL
  is revoked when the sheet closes; nothing is cached on disk.
- title "squat · week 3 · set 3", sub "sent Dec 9 · deleted Jan 8".
- client (the uploader): "delete clip" → confirm dialog ("delete this clip? your trainer won't be
  able to watch it. this can't be undone."). Not an undo toast: the object is gone for good.
- trainer: the `Reply` box (notes.tsx `Reply`) right under the video, same save-on-blur, same
  `LIMITS.exerciseNote`, so watching and answering are one screen.

**exercise detail** (`ExerciseDetail.tsx`)
- The selected week's clips list under the read-only `WorkoutNote`, same clip rows, both roles.
- Trainer in a client's space: `Reply` (notes.tsx) today returns nothing unless the week has a
  note or a reply. It also shows when the week has a live clip; the heading reads "week 3 form
  check" when there's a clip and no note, and the "deleted by your client" line only when a note
  was deleted (not for a clip with no note).

**notes** (`src/ui/notes.tsx`)
- `CoachLine` and `earlierNote`'s "last time … · coach: …" unchanged: a reply to a clip is a
  reply to that exercise and week, so the client reads it in the same places.

**clients overview** (`src/ui/screens/Clients.tsx`, `src/domain/clients.ts`)
- The notes flag becomes "2 notes, 1 clip to answer" (or "1 clip to answer"). `notesToAnswer`
  grows into `toAnswer(notes, replies, clips, programs, now)` returning `{ notes, clips }`: a clip
  is waiting when it's live, not expired, uploaded in the last `NOTES_DAYS`, and the reply for its
  exercise and week is missing or older than the clip's `createdAt`. A clip and a note in the same
  week both count until one reply newer than both exists.

**account / sync screen** (`src/ui/screens/Sync.tsx`)
- Client: on the storage line (phase 24) "clips: 1 waiting" when the queue isn't empty, and a
  "form-check clips" row: "3 on the server · 14 MB" and "delete all my clips" (confirm dialog).
- Trainer: "clip storage: 212 MB of 600 MB" (project-wide budget, from `form_clip_usage()`), so a
  trainer knows why a client's upload was refused.

## data model

### record kind `formVideos` (space record, `src/domain/kinds.ts`)
```ts
/** A form-check clip a client sent for one exercise in one week. The video is in Storage at `path`. */
interface FormVideo extends BaseRecord {
  programId: ID;
  exerciseId: ID;
  week: number;
  /** The set it shows, if the client said. */
  setNumber?: number;
  /** Storage object name in bucket form-videos: `{spaceId}/{userId}/{yyyymmdd}-{id}.mp4`. */
  path: string;
  durationMs: number;
  bytes: number;
  width: number;
  height: number;
  /** Epoch ms after which the server refuses to serve it (end of the UTC day in `path`). */
  expiresAt: number;
}
```
- id: fresh (`newId()`), not a slot id: several clips per exercise and week (≤ 3 live, checked on
  the phone; the server cap is per client, below).
- registry entry, after `noteReplies` so it pushes after the reply kind (push order = `KINDS`
  order):
  ```ts
  formVideos: space<FormVideo>({
    // A client's form-check clip; the trainer answers with a note reply. The video itself is in
    // Storage, never in the record (see docs/specs/phase-38-form-check-videos.md).
    role: 'log',
    refs: { exerciseId: 'exercises' },
    clientWritable: true,
    trainerWritable: false,
    noun: 'a form-check clip',
    check: (d) => id(d['programId']) && id(d['exerciseId']) && week(d['week']) &&
      opt(d['setNumber'], (v) => int(v, 1, LIMITS.sets)) && clipPath(d['path']) &&
      int(d['durationMs'], 1, CLIP.maxMs + 500) && int(d['bytes'], 1, CLIP.maxBytes) &&
      int(d['width'], 16, CLIP.maxSide) && int(d['height'], 16, CLIP.maxSide) && num(d['expiresAt'], 0),
  }),
  ```
- `role: 'log'` and `clientWritable` put it in `TRAINED_KINDS` (kinds.ts:279): a clip is training
  the client did, which is right for "was this program trained" and for `clientTraining` in
  backups. `trainerWritable: false` lands it in `TRAINER_UNWRITABLE` like `exerciseNotes`.
- `src/domain/checks.ts`: `CLIP = { maxMs: 30_000, maxBytes: 25 * 1024 * 1024, maxSide: 1280,
  perWeek: 3 }` and `clipPath(v)`: string matching
  `^[0-9a-f-]{36}/[0-9a-f-]{36}/\d{8}-[A-Za-z0-9_-]{1,40}\.mp4$`.
- deleted rows: deletion marker like every kind (`deletedAt`), `path` kept so the uploader's phone
  can still remove the object if that didn't happen yet.

### local-only table `clipQueue` (`src/db/db.ts`, not a kind)
```ts
interface QueuedClip {
  id: ID;                // the FormVideo id it will become
  spaceId: string;       // the space it's for, whichever space the phone shows later
  programId: ID; exerciseId: ID; week: number; setNumber?: number;
  op: 'upload' | 'delete';
  state: 'ready' | 'uploading' | 'failed' | 'refused';
  blob?: Blob;           // the prepared mp4 (upload only); dropped once sent
  durationMs: number; bytes: number; width: number; height: number;
  path?: string;         // from the reservation; also the object to delete for op 'delete'
  attempts: number; nextAt: number; refusal?: string; createdAt: number;
}
```
- A new Dexie version (the next free number when this lands; `db.ts:64` is 9 today) adds
  `formVideos: 'id, programId, exerciseId, updatedAt, dirty'` and `clipQueue: 'id, spaceId, state, nextAt'`.
- `clipQueue` is not in `KINDS`: never synced, never in a backup or export, emptied by
  `life.forget()` on sign-out and account deletion. Blobs in IndexedDB work in iOS Safari; a
  `QuotaExceededError` on put is shown as "not enough space on this phone".
- Preparing happens before the queue: only a finished mp4 is stored (the original file is never
  written to IndexedDB: a 4K source can be hundreds of MB).

### writes (`src/db/formVideos.ts`, new)
- `queueClip(input, prepared)`: puts a `clipQueue` row (`op: 'upload'`, `state: 'ready'`).
- `clipsFor(exerciseId, week)`: live, unexpired `formVideos` rows + queued uploads for it, for the
  clip rows (queued ones show their state).
- `deleteClip(id)`: soft-deletes the record (if it exists) in a `tx` and queues `op: 'delete'` with
  its `path`; a queued upload that hasn't been sent is simply dropped.
- `sweepExpired(now)`: soft-deletes this user's own records with `expiresAt < now` and queues
  their deletes (run by the queue, below).
- no undo for clip deletion (the object can't come back); `deleteClip` isn't wrapped in `withUndo`.

### export / import / backup
- program export (`src/domain/programImport.ts:39`): `NOT_EXPORTED.formVideos = 'clips are
  personal, expire, and their video is never in a file'` (the test that every space kind is in one
  of the two lists then passes).
- backup (`src/domain/backup.ts:61` builds every space's `records` from all of `RECORD_KINDS`): add
  `NOT_BACKED_UP: Partial<Record<RecordKind, string>> = { formVideos: '…' }` next to it, applied
  in `buildBackup` and in `parseRows` on restore (a hand-made file can't bring one in either), with
  a test that it's the only exclusion. Reason: a clip's video can't be in a backup (size, and it
  would outlive its 30 days in a file we don't control), and restoring the record alone would show
  rows whose video is gone. `BACKUP_VERSION` stays; old files have no `formVideos`.
- discard workout (`discardWorkout`): also `deleteClip`s the clips sent for that workout's exercises
  and week ("also deletes 1 clip" in its confirm text). A discarded workout didn't happen.
- deleted programs and exercises: clips are hidden by the same `liveTraining` rule as notes, and
  their object is left to expire (a restore within 30 days brings them back).

## server (supabase/schema.sql)
Nothing in the schema handles files today. New: one private bucket, its policies, a reservation
table and three functions; plus small changes to `push_records`, `leave_space`, `remove_client`
and `delete_account`. All re-runnable (`on conflict do update`, `drop policy if exists`, `create or
replace`).

**record kind**
- `records_kind_check` (line 66–67) adds `'formVideos'`; the client kind list in `push_records`
  (line 885) adds `'formVideos'`. `schema.test.ts` fails until both match `kinds.ts`.
- trainer refusal: next to the `exerciseNotes` one (~line 946), refuse `formVideos` from a trainer
  in a client's space ("only your client sends form checks"). In a personal space refuse it for
  everyone ("form checks are for a trainer's space"), so the feature can't be half-used there.
- client `formVideos` rows: refused unless `split_part(path,'/',1) = p_space::text`,
  `split_part(path,'/',2) = auth.uid()::text`, a reservation for that exact `path` by this user
  exists, and `expiresAt` equals the reservation's. So a record can't point at someone else's
  object or claim a longer life. A deletion marker (`deletedAt` set) skips the reservation check.

**bucket**
```sql
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('form-videos', 'form-videos', false, 26214400, array['video/mp4'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;
```
25 MB per file (under the free plan's 50 MB global upload limit), mp4 only, never public.

**reservations** — the server decides the object's name and expiry before upload, and the
budget is checked there (a storage insert policy can't see the size of what's coming).
```sql
create table if not exists public.form_clip_reservations (
  name text primary key,                -- the object name it allows
  space_id uuid not null references public.spaces (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  bytes bigint not null,
  expires_on date not null,
  created_at timestamptz not null default now()
);
alter table public.form_clip_reservations enable row level security;  -- no policies
revoke all on public.form_clip_reservations from anon, authenticated;
```
`reserve_form_clip(p_space uuid, p_id text, p_bytes bigint) returns table (name text, expires_at bigint)`,
security definer, `set search_path = ''`:
- caller is `'client'` in `p_space` (`member_role`) and the space isn't personal; `p_id` matches
  `^[A-Za-z0-9_-]{1,40}$`; `0 < p_bytes ≤ 26214400`.
- per-client cap: live clips of this user in this space (objects in `form-videos` under
  `{space}/{uid}/` whose date part ≥ today, plus reservations younger than 1 hour with no object)
  < 10 → else "10 clips is the limit: delete one first".
- per-day cap: reservations by this user today < 6.
- budget: sum of `(metadata->>'size')::bigint` over `storage.objects` in `form-videos` **and**
  `progress-photos` (phase 32), plus pending reservations, plus `p_bytes` ≤ the video budget
  (600 MB proposed, open question 3) → else "your trainer's clip storage is full".
- `pg_advisory_xact_lock` on a fixed key so two reservations can't race the budget.
- name = `{space}/{uid}/{to_char(current_date + 30, 'YYYYMMDD')}-{p_id}.mp4` (UTC date);
  `expires_at` = epoch ms of the end of that day. Old reservations (> 31 days) are deleted here too.

**storage policies** (`storage.objects`, bucket `form-videos`)
- helper `public.form_clip_readable(p_name text) returns boolean` (security definer, stable): the
  name parses (regex first, so no cast errors); the caller is a member of folder 1's space; the
  folder-2 user is still a `client` member of that space and the space isn't personal; the date
  part ≥ `current_date`. So access ends the moment the client leaves or is removed, the space or
  account is deleted, or the clip expires, with no storage delete needed for the cut-off itself.
- `select` (download, and `createSignedUrl` if ever used): `bucket_id = 'form-videos' and
  public.form_clip_readable(name)`. Readers are exactly the client and that space's trainer
  (one client per client space).
- `insert` (upload): `bucket_id = 'form-videos'` and a reservation with `name = objects.name`,
  `user_id = auth.uid()`, younger than 1 hour, and `member_role(space) = 'client'`.
- `delete`: `bucket_id = 'form-videos' and split_part(name,'/',2) = auth.uid()::text` (only the
  uploader). No `update` policy: no upsert, an object can't be overwritten.
- no policies for `anon`.

**leaving, removal, deletion**
- `leave_space` (line 330) and `remove_client` (line 309): after the membership goes, blank this
  space's `formVideos` records to deletion markers (same `jsonb_build_object` shape and
  `rev = nextval(...)` as `delete_account`, keeping `path` so phones can tidy up), and delete the
  space's reservations. The objects are already unreadable (policy) and go in the sweep.
- `delete_space` (line 348): records and reservations cascade; objects unreadable; sweep.
- `delete_account` (line 366): `formVideos` are blanked with the client's other records (they have
  `created_by`); add `'path'` to the kept fields. Reservations cascade with `auth.users`. The app
  first removes the user's objects itself (below); the sweep catches anything left.
- Supabase doesn't let SQL delete `storage.objects` rows (objects must go through the Storage
  API, which also removes the file), so none of these functions can delete the video itself.

**usage**
- `form_clip_usage()`: for a client, their live clips and bytes per space; for a trainer, the same
  per client space they train plus the project-wide total and budget (the total is not secret
  across trainers; there's one owner today, open question 3).

**sweep** (`supabase/functions/sweep-form-clips/index.ts`, new; the repo has no Edge Functions yet)
- Daily via `pg_cron` + `pg_net` calling the function with a secret header (both extensions are on
  the free plan). With the service role it lists `form-videos` objects and removes those whose date
  part < today, whose space no longer exists, or whose uploader is no longer a client member of it;
  at most 1,000 per run, logs counts only (no names).
- Without it, expired objects stop being served (policy) but keep using the budget until the
  uploader's phone sweeps them (open question 7: the alternative is a manual `pnpm` script the
  owner runs with the service key).

## sync and the upload queue (`src/sync/clipQueue.ts`, new)
The record follows the object: a `formVideos` record is written only after its upload finished,
so the trainer never sees a clip that isn't there, and the replicator needs no change.
1. `ready` → `reserve_form_clip(spaceId, id, bytes)`. A refusal sets `state: 'refused'` with the
   message (no retry until the user taps retry); network errors back off (30 s, 2 min, 10 min, then
   hourly; `nextAt`).
2. `uploading` → `storage.from('form-videos').upload(name, blob, { contentType: 'video/mp4',
   upsert: false })` with progress (`XMLHttpRequest` upload events through a thin wrapper, since
   `supabase-js` `upload` reports none). A 409 (already exists, from an earlier attempt that
   finished but wasn't recorded) counts as done.
3. done → in one `tx`: put the `formVideos` record (dirty, so the next sync pushes it) and delete
   the queue row with its blob. Then `syncNow()`.
4. `op: 'delete'` → `storage.remove([path])`; a 404 counts as done.
- Runs: after each sync (`runner.ts` already calls the replicator from `syncNow`), on the `online`
  event, and on app start; one clip at a time; only when signed in. The shown space doesn't matter
  (`spaceId` is on the row).
- The uploader's phone also runs `sweepExpired(now)` once a day.
- Clips larger than ~6 MB would be better as resumable (TUS) uploads; the prepared clip is ~3–7 MB
  (below), so a plain upload with whole-file retry is enough. Revisit if refusals show otherwise.
- Sign-out / account deletion: `deleteAccount` (`runner.ts:190`) first removes every object under
  `*/{uid}/` the user can list (best effort, online only, which `deleteAccount` already needs),
  then calls the RPC; `life.forget()` empties `clipQueue`. `leaveTrainer` (`runner.ts:205`) does the
  same for that space before `life.leave()`.
- Mixed app versions: an old app's `isValidRecord` doesn't know `formVideos` and skips those rows
  on pull (`replicator.ts`), so an old trainer phone just doesn't show clips; the update toast covers it.

## preparing a clip on the phone (`src/media/prepareClip.ts`, new, lazy-loaded)
What's feasible in a PWA on iOS in late 2026 (iOS 18/26 Safari; Chrome on Android is a superset):
- **capture**: `<input type="file" accept="video/*" capture="environment">` opens the system camera
  in standalone PWAs and returns a `File` (HEVC or H.264 `.mov`, often 4K or 1080p, with location
  metadata if the camera has location on). Without `capture` the picker offers the library.
  Chosen over in-app `getUserMedia` + `MediaRecorder`, which works on iOS (MP4 output) but adds a
  camera UI to build, permission prompts that repeat in standalone mode, and fragmented MP4s with
  no duration; the native camera is also what clients already know.
- **WebCodecs**: `VideoDecoder`/`VideoEncoder` have been in Safari since 16.4 with hardware H.264
  (and HEVC decode where `VideoDecoder.isConfigSupported` says so); audio codecs came later, and
  we don't need them (no audio). Demuxing/muxing MP4 needs a library: **mediabunny** (pure TS,
  WebCodecs-based, tree-shakable) or mp4box.js. Lazy `import()` it from the trim sheet so the main
  bundle doesn't grow; it's cached by the service worker for offline use after first load.
- **pipeline** (`prepareClip(file, { startMs, endMs }, onProgress)`):
  1. demux the file; take the first video track only (audio and every other track dropped).
  2. decode from the keyframe before `startMs` to `endMs`; drop frames outside the range and frames
     above 30 fps (by timestamp).
  3. scale so the long side ≤ 1280 (`OffscreenCanvas` → `new VideoFrame(canvas)`; keeps aspect),
     honouring the track's rotation (portrait clips stay portrait: rotation is written to the new
     track header, it isn't a privacy field).
  4. encode H.264 (`avc1.4d0028` Main, or Baseline if unsupported) at 2 Mbps, keyframe every 2 s.
  5. mux a fresh MP4 (`fastStart`, so it plays while downloading): only `ftyp`, `moov` with the
     one track, `mdat`. No `udta`/`meta`, so no `©xyz` / `com.apple.quicktime.location.ISO6709`,
     no make/model/software, no creation date from the source.
  - ~30 s × 2 Mbps ≈ 7.5 MB at most, typically 3–5 MB for a 15 s set. Encoding 30 s of 720p takes
    a few seconds with the hardware encoder; Screen Wake Lock keeps the phone awake meanwhile.
- **fallback** when decode or encode isn't supported (old iOS, an odd codec): **remux only**:
  copy the video packets from the keyframe before `startMs` to `endMs` into a fresh MP4 (still no
  audio, still no metadata, still ≤ 30 s), and accept it if ≤ 25 MB; otherwise "too large: record
  at 1080p or trim it shorter". The original bytes are **never** uploaded, in any path: if neither
  re-encode nor remux works, the clip is refused on the phone.
- the result is checked before it's queued: parses, one video track, duration ≤ 30.5 s, size ≤
  25 MB, long side ≤ 1280 (re-encode path) — the same numbers as `CLIP` and the bucket.
- slow motion: a slo-mo library clip is used as its file presents it (often real-time 120/240 fps,
  reduced to 30); the slowed playback isn't preserved (open question 8).
- if the app is backgrounded while preparing, WebKit may suspend the codecs: preparing fails with
  "keep the app open while preparing" and the user taps send again (the picked `File` is still in
  the sheet unless the page was reloaded).

## domain logic
`src/domain/formVideos.ts` (new, pure)
- `clipName(spaceId, userId, expiresOn: string, id)` / `parseClipName(name)` → `{ spaceId, userId,
  expiresOn, id } | undefined` (the same rules as the SQL helper; one test table drives both).
- `liveClips(clips, programs, exercises, now)`: not deleted, `expiresAt > now`, program and
  exercise live (same rule as notes).
- `clipsToAnswer(clips, replies, programs, now)` (used by `toAnswer` in `clients.ts`).
- `trimRange(sourceMs, startMs, endMs)`: clamps to `[0, source]`, length ≤ `CLIP.maxMs`, ≥ 1 s.
- `scaledSize(w, h, maxSide = 1280)`: even numbers (H.264), aspect kept, never upscales.
- `queueBackoff(attempts)`: 30 s, 2 min, 10 min, then 1 h.

## files to touch
- `src/domain/types.ts`: `FormVideo`.
- `src/domain/checks.ts`: `CLIP`, `clipPath`.
- `src/domain/kinds.ts` (+ test): `formVideos` entry after `noteReplies`.
- `src/domain/formVideos.ts` (+ test): names, live clips, to-answer, trim, size, backoff.
- `src/domain/clients.ts` (+ test): `notesToAnswer` → `toAnswer`; `flagText` for clips.
- `src/domain/programImport.ts`: `NOT_EXPORTED.formVideos`.
- `src/domain/backup.ts` (+ test): `NOT_BACKED_UP`, applied on build and parse.
- `src/db/db.ts`: new version with `formVideos` and `clipQueue`.
- `src/db/formVideos.ts` (+ test): queue, delete, sweep; `discardWorkout` deletes clips.
- `src/media/prepareClip.ts` (+ test): demux/trim/scale/encode/mux, fallback remux.
- `src/sync/clipQueue.ts` (+ test with a fake storage remote, like `testRemote.ts`).
- `src/sync/supabase.ts`: `reserveFormClip`, `uploadClip` (with progress), `removeClips`,
  `downloadClip`, `formClipUsage`.
- `src/sync/runner.ts`: run the queue after sync / online / start; object cleanup in
  `deleteAccount` and `leaveTrainer`.
- `src/ui/formVideo.tsx` (new): add-a-clip sheet, trim sheet, clip row, `ClipPlayer`.
- `src/ui/notes.tsx`: `Reply` shows for a week with a clip; heading text.
- `src/ui/screens/Logger.tsx`, `ExerciseDetail.tsx`, `Clients.tsx`, `Sync.tsx`.
- `supabase/schema.sql`: kind, bucket, reservations, policies, usage, push/leave/remove/delete changes.
- `supabase/functions/sweep-form-clips/index.ts` (new) and README deploy steps (secret, cron).
- `src/sync/schema.test.ts` and the PGlite sync tests: a small `storage` stub (below).
- `src/legal/privacy.html`.
- `package.json`: `mediabunny` (or mp4box.js) as a dependency.
- `e2e/form-check.spec.ts` (new); a synthetic test clip under `e2e/fixtures/`.
- `GLOSSARY.md`: the terms in "glossary" below.

## tests
unit (vitest):
- kinds/validate: a good `formVideos` row passes; rejects `durationMs: 31000`, `bytes` over 25 MB,
  `width: 1920`, a path with `../`, a path without the date, `setNumber: 0`; `formVideos` is in
  `TRAINED_KINDS`, `CLIENT_WRITABLE` and `TRAINER_UNWRITABLE`.
- formVideos: `clipName`/`parseClipName` round trip and rejects; `liveClips` hides expired,
  deleted, deleted-program and deleted-exercise clips; `trimRange` clamps; `scaledSize` 3840×2160
  → 1280×720, 1080×1920 → 720×1280, 640×480 unchanged, odd sizes made even.
- clients: `toAnswer` counts a clip with no reply, not one answered after it, again one sent after
  the reply, not one older than `NOTES_DAYS`; note + clip in one week answered by one reply.
- prepareClip: on a synthetic MP4 built in the test (a few frames written with the muxer, plus a
  `udta` box with a `©xyz` location and a `meta` ISO6709 key, plus an audio track): the output has
  one video track, no audio, and its bytes contain neither `©xyz`, `ISO6709`, nor the source's
  location string; trimming keeps only `[start, end]` (± one GOP in the remux path); the fallback
  path is taken when `VideoEncoder` is missing and refuses > 25 MB. (Encoding itself needs a
  browser: covered in e2e; the unit test runs the remux path in Node.)
- clipQueue (fake remote): reserve → upload → record written and blob dropped in one tx; offline
  leaves it `ready`; network error backs off; refusal stops with the message; 409 counts as done;
  delete op removes the object and survives a 404; a clip queued for space A uploads while the
  phone shows space B; sign-out empties the queue.
- db: `deleteClip` soft-deletes and queues; `discardWorkout` deletes that workout's clips; the
  program export leaves `formVideos` out; a backup leaves them out and a restore ignores them.

sync and server (PGlite, ADR 0001; PGlite has no `storage` schema, so the test setup creates a
minimal stub: `storage.buckets`, `storage.objects (bucket_id, name, owner, metadata)`,
`storage.foldername()`, RLS on, and runs the policies from `schema.sql` against it):
- reservations: a client gets a name in its own folder with expiry +30 days; a trainer, a
  stranger and a personal space are refused; the 11th live clip, the 7th of a day, and one over
  the budget (counting `progress-photos` objects) are refused; two concurrent reservations can't
  both take the last space.
- policies: the client and that space's trainer can select; another trainer, another client, and
  `anon` can't; after `leave_space`, `remove_client`, `delete_space` or `delete_account` nobody
  can; an object with yesterday's date can't be read; insert without a reservation, with someone
  else's reservation, or an hour-old one is refused; only the uploader can delete; update refused.
- `push_records`: a client's `formVideos` with a foreign space, another user's folder, no
  reservation, or a longer `expiresAt` is refused on its own (the rest of the push lands); a
  trainer's is refused in a client's space; anyone's in a personal space is refused; a deletion
  marker is accepted.
- `leave_space` / `remove_client` blank the space's `formVideos` to markers with a new `rev`;
  `delete_account` keeps `path` in the marker.
- `schema.test.ts`: `records_kind_check` and the client kind list include `formVideos`.

e2e (playwright, 390×844, Chromium for WebCodecs; Storage requests answered by `page.route` on
`**/storage/v1/**` with an in-memory store, since the e2e server has no Storage):
- `form-check.spec.ts`: as a client in a trainer fixture's space, log a set with ✓ (still 2 taps),
  "add a clip" → choose from library (`setInputFiles` with the synthetic fixture: a 10 s generated
  test pattern with an audio track and a location atom) → trim to 3–8 s, set 2 → send → row goes
  preparing → uploading → "sent · deleted …"; the uploaded body has no audio track and no location
  atom; offline (`context.setOffline`) a second clip stays "waiting to upload" and goes after going
  online; as the trainer, the card says "1 clip to answer", the clip plays in the player, a reply
  saved there shows to the client as "coach: …" and clears the flag; the client deletes a clip →
  confirm → row gone and the object deleted.
- manual before release (not automatable here): record and pick on a real iPhone in the installed
  PWA (HEVC 4K source, portrait, slo-mo), check playback on the trainer's iPhone, and inspect a
  downloaded object with `exiftool`/`ffprobe` for location and audio.

## privacy & security
privacy policy (`src/legal/privacy.html`), dated update:
- "What we store": a new item **Form-check clips, if you send them:** short videos (up to 30
  seconds) you record or choose to show your trainer how a set went, with which exercise, week and
  set they're for, and their length and size. The app removes sound and location and other
  details stored in the video file on your phone before sending it. Clips show you (and anything
  else in frame), so film only yourself.
- "Where it's kept": clips are stored in our file storage (Supabase Storage, same provider and
  region as the database), not in the database; they're on your phone only until they're sent.
  Clips are **not** in backups or program exports.
- "Who can see it": you and the trainer of the space you sent it in. They're fetched only by a
  signed-in member of that space; there are no public links. Your trainer can watch a clip while
  it's kept; like anything shown on a screen, we can't stop them saving or recording it.
- "How long": each clip is deleted 30 days after it was sent, or sooner when you delete it, leave
  your trainer, your trainer removes you or deletes your space, or you delete your account.
- note that video of a person can be sensitive (it may show health or body information); it's used
  only to show to that trainer, never analysed by us or anyone else.

threats and how they're handled:
- reading another client's clip: object names include the space and user ids (not secret), so
  access never relies on the name: every read goes through `form_clip_readable` (membership, client
  still in the space, not expired). Downloads use the user's session; no signed URL is created, so
  no bearer link exists to leak (open question 9).
- writing into someone else's folder or overwriting a clip: insert needs this user's own fresh
  reservation for that exact name; no update policy; delete only in one's own folder.
- pointing a record at another object or extending expiry: `push_records` checks path and
  `expiresAt` against the reservation.
- storage exhaustion: 25 MB bucket cap, 10 live clips per client, 6 a day, project budget checked
  under a lock; the budget includes progress photos so neither feature can crowd the other out
  silently.
- content type: bucket allows only `video/mp4`; the phone only ever uploads its own freshly muxed
  file. The player is a `<video>` from a blob URL; nothing is rendered as HTML.
- metadata: location, device and dates are removed by construction (new container, single track),
  tested on a fixture with a location atom.
- lingering data: access is cut by policy immediately on leave/remove/delete; files go in the
  daily sweep. The cut-off doesn't depend on the sweep running.
- the Edge Function holds the service role key: it rejects any call without the secret header that
  only `pg_cron` sends, does one thing (remove objects by rule), logs no names.
- security review of `schema.sql` changes and the function before release, as every phase.

## open questions
1. **Non-goal**: "exercise videos" is a stated non-goal. Is a client's form-check clip (user
   content, private to their trainer, 30-day life) acceptable? **Recommend yes**, and reword the
   non-goal to "exercise demo videos"; if no, this phase is dropped and the reply box stays text.
2. Retention: 30 days after upload (flat), or "until the trainer replies + 7 days"? **Recommend
   30 days flat**: the policy can enforce it from the name alone, it's easy to explain, and a
   trainer who's away for a week still sees it.
3. Budget on the free plan (1 GB shared with phase 32 photos): **recommend 600 MB for clips, 300 MB
   for photos, 100 MB headroom** (~120 clips at 5 MB: with 10 per client, ~12 clients at the cap
   at once). Past that, the Pro plan ($25/month, 100 GB) is the answer, not tighter caps. Also:
   egress (free plan ~5 GB/month) at ~3 views per clip is ~300 clips a month.
4. Audio: **recommend none** (smaller, no codec trouble on iOS, no other people's voices from the
   gym floor); a client who wants to explain writes the workout note.
5. Attach to exercise + week (with an optional set number) or to a logged set? **Recommend
   exercise + week**: it's what notes and replies are keyed by, so the reply needs no new record,
   and a clip of a set that wasn't logged yet still has a home.
6. Personal spaces (an individual filming themselves to review): **recommend out** of this phase;
   if wanted later, local-only (never uploaded) avoids every storage question.
7. Server sweep as an Edge Function on `pg_cron` (first Edge Function in the repo, a deploy step
   in the README) or a script the owner runs by hand with the service key? **Recommend the Edge
   Function**: the policy already cuts access, but only a sweep frees the budget after leaves and
   account deletions.
8. Slow motion from the library: keep slowed playback (needs reading Apple's rate-ramp metadata,
   or encoding at the stretched timestamps) or play real time? **Recommend real time** for now.
9. Playback by authenticated download (no URL exists) or a short-lived signed URL (starts sooner,
   streams with range requests)? **Recommend download**: clips are ≤ 7.5 MB and a signed URL is a
   bearer link the native player or share sheet could leak; if streaming is wanted, signed URLs of
   ≤ 10 minutes (a shorter life breaks iOS range requests mid-clip).
10. Can the trainer delete a client's clip (to free budget)? **Recommend no**: it's the client's;
    the trainer's lever is asking, and clips expire anyway.
11. Phase 37 (coach-client messaging): if it lands first, should a clip be a message attachment
    instead of a per-exercise item? **Recommend keeping it per exercise and week** (it's about a
    set), and letting messaging link to it.

## glossary
Proposed terms for `GLOSSARY.md` (not edited in this phase's spec):
- **form check**: a short clip a client sends their trainer to show how a set of one exercise
  went, in one week. Answered with the note reply for that exercise and week.
- **clip**: the video of a form check: ≤ 30 s, no sound, prepared on the phone, kept in file
  storage for 30 days. Its record (`formVideos`) is a space record, role training log.
- **clip reservation**: the server's permission to upload one clip: it fixes the object's name
  and expiry and counts against the clip budget.
- **clip budget**: how much file storage form checks may use across the project (shared with
  progress photos).
- **upload queue**: clips waiting on this phone to be sent (or deleted on the server); local only,
  never synced or backed up.

## suggested slices
1. **server**: bucket, reservation table and RPC, `form_clip_readable` and the four policies,
   `formVideos` kind in `records_kind_check`/`push_records` with its checks, leave/remove/account
   changes, `form_clip_usage`; the PGlite storage stub and tests. No UI.
2. **preparing**: `prepareClip` (re-encode + remux fallback), the trim sheet, metadata and audio
   stripping tests, lazy-loaded dependency.
3. **queue and records**: `formVideos` kind on the phone, Dexie version, `clipQueue`, upload and
   delete paths, clip rows in the logger and exercise detail, player, `Reply` for clip-only weeks,
   `form-check.spec.ts`.
4. **lifecycle**: expiry sweep on the phone, the Edge Function sweep + cron + README, cleanup in
   `deleteAccount`/`leaveTrainer`, `discardWorkout`, backup and export exclusion.
5. **trainer view and policy**: `toAnswer` and the clients overview flag, usage lines on the sync
   screen, privacy policy, GLOSSARY terms, manual iPhone checklist.
