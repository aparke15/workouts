# phase 32: progress photos

> first draft. Expands "optional, low priority → progress photos" and open decision 1 ("can
> trainers ever see photos?") in `workouts-plan.md`. Photos are the most sensitive data the app
> would hold: the security section below is part of the spec, not an appendix.

## goal
A lifter takes (or picks) a photo every few weeks, tags the pose (front, side, back), and later
puts two dates side by side to see a change the scale and tape don't show. Photos are the
lifter's own **account records**, like body weight (phase 7) and check-ins: they follow the
account across spaces, live on the phone first, and sync through a private storage bucket that
only the owner can read. A client can choose to show individual photos to a trainer, per
trainer, off by default, and stop at any time. Nothing about a photo leaves the phone before it
has been resized and re-encoded, which removes EXIF metadata including GPS location.

## scope
in:
- a new **record kind** `progressPhotos` in the account **record set**: metadata only (date,
  pose, size, shared or not). The image bytes are not records: they live in Supabase Storage and
  in a local, unsynced Dexie table.
- add a photo: pick from the library or take one with the phone's own camera UI (`<input
  type=file accept="image/*">`), resize to 1600px on the long edge, re-encode as JPEG (no EXIF),
  make a 320px thumbnail, pick the pose and the day, save. Works offline; uploads later.
- a **photos** section on the progress tab: a grid of thumbnails grouped by date, filtered by
  pose; tap → full view; a **compare** view with two dates side by side for one pose.
- delete a photo (confirm sheet; files removed from storage too); delete the account deletes
  every photo file first.
- a private storage bucket `progress-photos`, one folder per account, owner-only RLS, uploads
  limited to the account's own folder, JPEG only, size-capped, and a count cap per account.
- a per-account cap: 200 photos (open question 2).
- sharing: a third flag `photos` on the client's `body_shares` row for a trainer ("share progress
  photos with {trainer}"), and a per-photo `shared` mark. A trainer sees a photo only when both
  are on. Read-only, never cached on the trainer's phone beyond the screen showing it.
- offline: thumbnails of every photo cached on each of the account's phones; full images cached
  on view, least recently used dropped first.
- local-only builds (no Supabase configured): photos live only on the phone.
- photos are **left out of backups** (phase 24) and say so.
- privacy policy and README updates.

out (non-goals for this phase):
- a live camera screen with a "ghost" overlay of the last photo for lining up (needs
  `getUserMedia`, its permission prompt and a camera UI of our own; open question 5).
- crop/rotate/brightness editing in the app (the phone's own editor does it before picking).
- body measurements or weigh-ins drawn onto photos; slider/overlay compare (side by side only).
- video, burst, more than one photo per pose per day being treated specially (they're allowed,
  just shown in order).
- face blurring or automatic cropping of the face (open question 6).
- end-to-end encryption of the files (security section, "what this doesn't protect against").
- downloading all photos as a zip, or photos in a backup file (open question 4).
- photos in a **program export**, on the calendar, or on the clients overview card.
- a trainer taking or uploading photos for a client; a trainer commenting on a photo.
- Apple Health / Google Photos integration (native, so out under "no app store").

### against the plan's constraints
- **PWA, no app store**: everything here works in Safari and Chrome on the phone with standard
  APIs (`<input type=file>`, `createImageBitmap`, canvas `toBlob`, IndexedDB). No native wrapper.
- **≤2-tap logging**: untouched. Photos are never on the logging path (logger, workout tab);
  adding a photo is a progress-tab action like logging body weight.
- **local-first**: the photo is usable on the phone the moment it's saved; upload is a step of
  the **sync run**. A phone that never signs in keeps photos only locally.
- **non-goals ("social features")**: no feed, no likes, no public links. Sharing is one person
  (the client) letting one trainer read specific photos, the same model as body weight.
- **privacy policy updates when storing new data**: required, see "privacy policy".
- **budget**: the free Supabase plan has 1 GB of storage for everyone. The cap and the per-file
  size limit keep one account under ~60 MB; see open question 2 for what that means at scale.

## user stories
- as a lifter, on the progress tab I tap "+ photo", pick a photo I took this morning, tap "side",
  tap save. It shows in the grid at once, even on the gym's dead wifi.
- as a lifter, I take front, side and back on the same morning every four weeks; the grid shows
  them as one row per date.
- as a lifter, I pick "front", tap compare, and see my first front photo beside my latest one;
  I change either side to another date.
- as a lifter, I delete a photo I don't like; it's gone from every phone and from the server.
- as a lifter, I know a photo I post here doesn't carry where it was taken.
- as a lifter with two phones, a photo taken on one shows (as a thumbnail, offline too) on the
  other after the next sync.
- as a client, I turn on "share progress photos with Sam", then mark the two photos I want Sam
  to see. Sam sees those two and nothing else; when I unmark one, or turn sharing off, or leave
  Sam, Sam can't open them any more.
- as a trainer, on a client's progress tab I see the photos they chose to share, and can compare
  two of them; otherwise "{name} doesn't share photos with you".
- as a lifter deleting my account, every photo file is deleted before my login is.
- as a lifter on a build without sync, I can still keep photos, and the app tells me they exist
  only on this phone and aren't in backups.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `bg-panel`, `border-line`,
`text-miss` …) so every theme and high contrast keep working. Images get a `bg-panel` frame so a
dark photo on a dark theme still has an edge.

### progress tab (`src/ui/screens/Progress.tsx`)
A **photos** section after the body section (`BodySection`, `Progress.tsx:140`; after phase 22's
measurements if that lands first), chosen the same way: own photos (`MyPhotos`) unless the shown
space is a client's space seen as its trainer (`sp.role === 'trainer' && !sp.personal`), then
`ClientPhotos`.

`MyPhotos`:
- header row: `photos` + `+ photo` (button, h-11), like `BodyWeight`'s header in
  `src/ui/components/Body.tsx:79`.
- pose filter: `Segmented` all · front · side · back (default all).
- grid: one row per date, newest first: the date (`nov 12`) on the left, then that date's
  thumbnails (3-col grid, square crop `object-cover`, ≥96px, `aria-label="front, nov 12"`). Show
  the 6 newest dates; "show all (14 dates)" expands. A photo shared with a trainer has a small
  "shared" pill on its thumbnail (text, not only an icon).
- a photo whose upload is waiting shows a small "not uploaded yet" pill; one whose file can't be
  read here (thumbnail missing and offline, or gone from storage) shows a `bg-panel` tile with the
  pose name and "offline" or "missing".
- `compare` button (h-11) under the grid, enabled with ≥2 photos of one pose.
- empty: `<Empty>` "take a photo every few weeks (front, side, back) and compare them here.
  photos are private to you."
- at the cap: `+ photo` disabled, caption "200 photos is the limit. delete some to add more."
- local-only build: a caption under the header, "photos are kept only on this phone and aren't
  in backups."

**add photo** (`AddPhotoSheet`, one `BottomSheet`, no nested modal):
1. tapping `+ photo` opens the system picker directly (hidden `<input type=file
   accept="image/*">`, no `capture`, so iOS and Android both offer camera or library).
2. after picking, the sheet opens with a "preparing…" state while the image is resized (≈0.3–1 s
   on a phone), then shows the processed preview (what will be stored, not the original).
3. pose: `Segmented` front · side · back. Preselected: the pose not yet taken on this day in
   front→side→back order (so three photos in a row go front, side, back with no extra taps), else
   front.
4. day: `<input type=date max=today>`, prefilled from the photo's own date taken (read locally
   from EXIF `DateTimeOriginal` before it's discarded), else today. Only the date is kept.
5. when the shown space is a trainer's space and the client shares photos with them: a checkbox
   "show this one to {trainer}" (unticked). Hidden otherwise.
6. `save` (h-12, primary). Toast "photo saved"; no undo toast (see delete).
- errors in one line in the sheet: "this photo's format can't be read here. take a new one, or
  export it as JPEG first." (HEIC on some Android browsers); "phone storage is full: free some
  space and try again."; "200 photos is the limit".

**photo view** (`PhotoView`, full screen route `#/progress/photo/<id>`, new `Route` in
`src/ui/router.ts`): the image fit to the screen width, date and pose above, and a bottom bar
(thumb zone): `‹` / `›` (previous/next photo of the same pose), `compare`, and `⋯` opening a
sheet with: change pose, change date, "show to {trainer}" (one checkbox per trainer the client
shares photos with; see data model for why it's one mark), and `delete photo` (danger). Swipe
left/right also moves between photos; the buttons are the accessible path.

**delete**: confirm sheet "delete this photo? it's removed from all your phones and from our
server. this can't be undone." No undo toast: once the files are removed from storage there's
nothing to restore, and keeping deleted pixels around for an undo window is the wrong default
for this data.

**compare** (`PhotoCompare`, route `#/progress/compare/<pose>`):
- two columns, each ~183px wide at 390px (gap 8px), 3:4 frames, `object-contain`, the date over
  each. Default left = oldest photo of that pose, right = newest.
- under each column a date picker: a horizontal strip of that pose's dates (chips h-11,
  `aria-pressed`), scrolled to the chosen one. Picking the same date on both sides is allowed.
- the pose `Segmented` on top switches pose, keeping "oldest vs newest" for the new pose.
- caption between: "12 weeks apart" (from the two dates) and, if the lifter has weigh-ins near
  both dates (±3 days), "182 → 176 lb". Read from `bodyEntries`, nothing stored.
- tap a side → that photo's `PhotoView`. Landscape is not special-cased.

### account tab (`src/ui/screens/Sync.tsx`, `SpaceActions`)
For a client, under "share my body weight with {who}" (`Sync.tsx:104`) and the check-in share:
a third checkbox **"share progress photos with {who}"**, hint "they see only the photos you
choose to show them. off by default; turn it off any time." Saved at once (same optimistic
`want` pattern). Turning it on doesn't share any photo: it enables the per-photo checkbox and
toasts "now pick which photos {who} can see (progress → photos)". Turning it off: toast
"stopped sharing photos with {who}"; the per-photo marks stay (so turning it back on restores
the same set; see edge cases).

The **delete account** sheet (`Sync.tsx:145`) adds "and every progress photo" to its text, and
shows progress ("deleting photos… 12 of 40") before the account call.

The **backup** section (phase 24) adds one line under the buttons: "photos aren't in backups."
(only when the account has any).

### trainer: a client's progress tab (`ClientPhotos`)
- header `photos`, no `+ photo`. Pose filter and grid as above, only shared photos; compare
  works among them.
- none shared, or sharing off: `<Empty>` "{name} doesn't share photos with you, or hasn't chosen
  any. they can turn sharing on in their account tab."
- loads only when the section scrolls into view (`IntersectionObserver`), never in the
  background, and needs to be online: offline shows "photos need a connection."
- no offline cache, no download/save button, `draggable=false`, `user-select: none`; this is not
  real protection (screenshots), and the client copy says so.

## data model

### record kind (`src/domain/kinds.ts`, `src/domain/types.ts`)
```ts
export const POSES = ['front', 'side', 'back'] as const;
export type Pose = (typeof POSES)[number];

/**
 * One progress photo's metadata (GLOSSARY: Progress photo). The image itself is not a record:
 * it's two files in the progress-photos bucket, `<account id>/<id>/full.jpg` and `thumb.jpg`,
 * and copies of them on the phone (photoFiles). Account record: it follows the person.
 */
export interface ProgressPhoto extends BaseRecord {
  /** The day the photo shows, local time: YYYY-MM-DD. */
  date: string;
  pose: Pose;
  /** Of the stored full image (after resizing), px. */
  width: number;
  height: number;
  /** Size of the stored full image, bytes. */
  bytes: number;
  /** Visible to the trainers this account shares photos with. Unset: private. */
  shared?: boolean;
}
```
- `id`: `newId()` (`src/db/db.ts:98`, `crypto.randomUUID()`), lowercase, so it's safe in a
  storage path. Not slot-derived: two photos of the same pose and day are two photos.
- kinds entry:
  ```ts
  progressPhotos: account<ProgressPhoto>({
    noun: 'a progress photo',
    backup: false,
    check: (d) => UUID.test(String(d['id'])) && typeof d['date'] === 'string' && DATE.test(d['date']) &&
      oneOf(d['pose'], POSES) && int(d['width'], 1, 4096) && int(d['height'], 1, 4096) &&
      int(d['bytes'], 1, PHOTO_MAX_BYTES) && opt(d['shared'], (v) => typeof v === 'boolean'),
  }),
  ```
  `UUID` is a new regex in `src/domain/checks.ts` (`/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/`).
- `backup: false` is a new optional field on a kind definition (like `clientWritable`), with
  `BACKUP_ACCOUNT_KINDS = ACCOUNT_KINDS.filter((k) => KINDS[k].backup !== false)` exported next
  to `ACCOUNT_KINDS` (`kinds.ts:264`). See "backups".
- one `shared` mark, not a mark per trainer: a client with two trainers (two client spaces) who
  shares photos with both shows marked photos to both. Rare, and a per-trainer list would mean a
  server join on JSON arrays for every storage read. The share sheet says "show to your
  trainers" when there's more than one. (Open question 3.)
- why the files aren't records: a 300 KB image doesn't fit the 10 KB record limit
  (`push_account_records`, schema.sql ~line 486), would ride every pull to every phone, and
  would land in every backup. Not base64 thumbnails in the record either (8–10 KB each: at the
  limit, and 200 of them = 2 MB on every catch-up).

### local files (`src/db/db.ts`), not synced
Dexie **version 10** (or the next free number: other phases specced at the same time may add
versions first):
```ts
// v10: progress photo files on this phone (not records: never synced or backed up).
this.version(10).stores({ progressPhotos: 'id, date, updatedAt, dirty', photoFiles: '[photoId+size], photoId, usedAt' });
```
```ts
export interface PhotoFile {
  photoId: ID;
  size: 'full' | 'thumb';
  /** JPEG bytes. ArrayBuffer, not Blob: Blobs in IndexedDB were unreliable on older iOS Safari. */
  data: ArrayBuffer;
  /** Not yet in storage: never evicted, uploaded by the next sync run. */
  pending?: 1;
  /** Last shown, epoch ms (least recently used full images go first). */
  usedAt: number;
}
```
- `photoFiles` is **not** in `TABLES` (`db.ts`): `repo.ts:33` opens a transaction over every
  table in `TABLES`, and binary rows have no business in program writes. No `creating`/`updating`
  dirty hooks either (it isn't a kind). The `progressPhotos` kind gets them as every kind does.
- `src/db/photos.ts` (new) owns both tables: `addPhoto`, `updatePhoto`, `deletePhoto`,
  `listPhotos`, `photoFile(id, size)`, `trimCache()`, `clearPhotoFiles()`.
- `clearAccount` (`src/sync/spaceLifecycle.ts:64`) clears `photoFiles` too, so sign-out and
  account deletion (`forget()`, line 256) leave no pixels on the phone. Not on a space switch:
  photos are the account's.

### cache budget
- thumbnails (≈15–25 KB each): kept for every live photo on every phone of the account; at the
  cap that's ≤5 MB. Fetched by the sync run's photo step, so the grid works offline.
- full images (≈200–400 KB): `pending` ones always kept; others cached when viewed, at most
  `FULL_CACHE = 30` or 12 MB, oldest `usedAt` evicted by `trimCache()` after each view.
- local-only builds keep every full image (it's the only copy); the cap bounds it at ~80 MB.
- iOS: Safari evicts script-written storage of a site unused for 7 days unless it's on the home
  screen; home-screen apps get a much larger quota (iOS 17+: a share of free disk, before that
  ~1 GB with prompts). On the first photo, call `navigator.storage.persist()` (ignore a refusal)
  and, if the app isn't running standalone (`matchMedia('(display-mode: standalone)')`) on a
  local-only build, show once: "add workout guy to your home screen so Safari doesn't clear your
  photos." `QuotaExceededError` on write: `trimCache()` to zero full images and retry once, then
  the "phone storage is full" error; nothing half-written (one Dexie transaction for both files
  and the record).

### validation and limits (`src/domain/photos.ts`, new, pure)
```ts
export const PHOTO_CAP = 200;            // live photos per account
export const FULL_EDGE = 1600, THUMB_EDGE = 320; // px, long edge
export const PHOTO_MAX_BYTES = 600_000;  // full; bucket limit below
export const THUMB_MAX_BYTES = 60_000;
export const JPEG_QUALITIES = [0.82, 0.72, 0.6] as const; // step down until under the target
export const TARGET_BYTES = 350_000;
export function fitWithin(w: number, h: number, edge: number): { w: number; h: number }; // never upscales
export function photoPath(user: ID, photo: ID, size: 'full' | 'thumb'): string; // `${user}/${photo}/${size}.jpg`
export function nextPose(sameDay: Pose[]): Pose; // front → side → back, then front
export function byDate(photos: ProgressPhoto[], pose?: Pose): { date: string; photos: ProgressPhoto[] }[]; // newest first
export function compareDefaults(photos: ProgressPhoto[], pose: Pose): { left?: ProgressPhoto; right?: ProgressPhoto };
export function weeksApart(a: string, b: string): number;
export function nearWeighIn(entries: BodyEntry[], date: string, days = 3): BodyEntry | undefined;
export function exifDate(bytes: ArrayBuffer): string | undefined; // DateTimeOriginal → YYYY-MM-DD, else undefined
export function hasExif(jpeg: ArrayBuffer): boolean; // any APP1 "Exif\0\0" or XMP segment
```
`exifDate` reads only the one tag from the original's bytes (bounded: first 128 KB, no
allocation per tag, any parse error → `undefined`); the original never leaves the function that
processed it.

### image processing (`src/ui/photoProcess.ts`, browser-only)
1. `createImageBitmap(file, { imageOrientation: 'from-image' })`: applies the EXIF orientation,
   so the stored pixels are upright and orientation no longer depends on metadata.
2. draw onto a canvas (`OffscreenCanvas` where available, else a detached `<canvas>`) at
   `fitWithin(w, h, FULL_EDGE)`, `imageSmoothingQuality = 'high'`; again at `THUMB_EDGE`
   (thumbnail from the full canvas, not the original, so they match).
3. `toBlob('image/jpeg', q)` for each `q` in `JPEG_QUALITIES` until ≤ `TARGET_BYTES`; still over
   `PHOTO_MAX_BYTES` at 0.6 → retry once at 1280px; then refuse ("this photo is too large to
   store"). JPEG, not WebP: Safari's canvas can't encode WebP.
4. **assert** `!hasExif(full) && !hasExif(thumb)` (a canvas re-encode carries no metadata; the
   check guards against a browser ever changing that). Failing it refuses the photo.
5. `bitmap.close()`, release canvases, drop the `File` reference. The original is never written
   to IndexedDB, never uploaded, never logged.
- HEIC: iOS hands the picker's result over as JPEG in most cases and decodes HEIC itself; a
  browser that can't decode it rejects `createImageBitmap` → the format error above.
- Memory: a 48 MP photo decodes to ~190 MB; if `createImageBitmap` supports `resizeWidth`
  (Chrome, Safari 17+), decode straight at ≤3200px first.

## server (supabase/schema.sql)

### account records
- `account_records_kind_check` (line ~419) and the kind list in `push_account_records`
  (~line 477) gain `'progressPhotos'`. The 10 KB / 20,000-row rules are unchanged (a photo
  record is ~250 bytes).
- `src/sync/schema.test.ts` kind lists gain it (the "kinds match" test).
- the record cap (200 live) is enforced by the app and by storage (below); a client that skips
  the app can write 20,000 metadata rows but can't store more than the bucket's count allows,
  and metadata without files shows as "missing".

### bucket
```sql
-- ---------- progress photos ----------
-- Private: no public URLs. Each account writes and reads only its own folder (<user id>/…);
-- a trainer reads a client's photo only while the client shares photos with them and has marked
-- that photo shared. Files are JPEGs the app made (resized, no EXIF); 2 per photo.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('progress-photos', 'progress-photos', false, 600000, array['image/jpeg'])
  on conflict (id) do update set public = false, file_size_limit = 600000, allowed_mime_types = array['image/jpeg'];
```

### helpers (security definer, `search_path = ''`, like the rest)
```sql
-- The photo id of a progress-photos object name `<user>/<photo>/<size>.jpg`, if it's one this
-- app would write; null otherwise.
create or replace function public.photo_object_ok(p_name text) returns boolean
language sql immutable set search_path = '' as $$
  select p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/(full|thumb)\.jpg$';
$$;

-- May the signed-in account read this progress photo object? Its owner always; the trainer of a
-- client space the owner is a client in, while that client shares photos with the space and the
-- photo's record is marked shared and not deleted.
create or replace function public.can_read_photo(p_name text) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.photo_object_ok(p_name) and (
    split_part(p_name, '/', 1) = auth.uid()::text
    or exists (
      select 1
      from public.body_shares b
      join public.space_members c on c.space_id = b.space_id and c.user_id = b.user_id and c.role = 'client'
      join public.space_members t on t.space_id = b.space_id and t.user_id = auth.uid() and t.role = 'trainer'
      join public.account_records a on a.user_id = b.user_id and a.kind = 'progressPhotos' and a.id = split_part(p_name, '/', 2)
      where b.user_id::text = split_part(p_name, '/', 1) and b.photos
        and a.data->'shared' = 'true'::jsonb and coalesce(jsonb_typeof(a.data->'deletedAt'), 'null') = 'null'
    ));
$$;

-- How many progress photo files this account has stored.
create or replace function public.my_photo_files() returns bigint
language sql stable security definer set search_path = '' as $$
  select count(*) from storage.objects o
  where o.bucket_id = 'progress-photos' and split_part(o.name, '/', 1) = auth.uid()::text;
$$;
```

### storage policies (`storage.objects`)
```sql
drop policy if exists "photo owners upload" on storage.objects;
create policy "photo owners upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'progress-photos' and public.photo_object_ok(name)
    and split_part(name, '/', 1) = auth.uid()::text
    and public.my_photo_files() < 400);           -- 200 photos × 2 files
drop policy if exists "photo readers" on storage.objects;
create policy "photo readers" on storage.objects for select to authenticated
  using (bucket_id = 'progress-photos' and public.can_read_photo(name));
drop policy if exists "photo owners delete" on storage.objects;
create policy "photo owners delete" on storage.objects for delete to authenticated
  using (bucket_id = 'progress-photos' and split_part(name, '/', 1) = auth.uid()::text);
-- No update policy: files never change (upsert off). A new edit of a photo is a new photo.
```
- `anon` gets nothing (no policy names it). The bucket isn't public, so `getPublicUrl` 404s.
- the count check races (two uploads at once can both pass at 399): worst case one extra file;
  acceptable for a budget guard.
- an insert with `upsert: false` needs only the insert policy; `remove()` needs `select` and
  `delete`, both of which the owner has.

### sharing (`body_shares`, extending phase 13/16's per-flag row)
- `alter table public.body_shares add column if not exists photos boolean not null default
  false;` Existing rows mean nothing new: no existing consent widens.
- `set_share(p_space, p_what, p_on)` (~line 553) accepts `'photos'`: the `p_what in (…)` list,
  the insert's values (`p_what = 'photos' and p_on`), the `on conflict … set photos = case …`,
  and the tidy-up delete `… and not b.photos`. (Phase 22 adds `measurements` the same way;
  whichever lands second merges both.)
- `set_photo_share(uuid, boolean)` and `my_photo_shares()` (same shape as the check-in ones,
  `b.photos`), plus for the trainer:
  ```sql
  -- For the trainer of a client space: the client's progress photos that they show this trainer
  -- (metadata, newest first), with each file's object name. Nothing when they don't share.
  create function public.shared_photos(p_space uuid)
  returns table (id text, data jsonb, path text) …
    -- member_role(p_space) = 'trainer' or raise 42501, like shared_body_entries
    select a.id, a.data, b.user_id::text || '/' || a.id
    from public.body_shares b
    join public.space_members m on m.space_id = b.space_id and m.user_id = b.user_id and m.role = 'client'
    join public.account_records a on a.user_id = b.user_id and a.kind = 'progressPhotos'
    where b.space_id = p_space and b.photos and a.data->'shared' = 'true'::jsonb
      and coalesce(jsonb_typeof(a.data->'deletedAt'), 'null') = 'null'
    order by a.data->>'date' desc, a.id
    limit 200;
  ```
- `remove_client`, `leave_space` and `delete_space` already delete the `body_shares` row
  (lines 322, 341, cascade), which ends photo access in the same statement: `can_read_photo`
  checks the live row and live membership on every read. Nothing to add, but test it.
- the function grant list at the end of the file (~line 1005) gains `set_photo_share`,
  `my_photo_shares`, `shared_photos`, `can_read_photo`; `photo_object_ok` and `my_photo_files`
  are granted to `authenticated` too (the storage policies run as the caller).

### account deletion
Storage files can't be deleted with SQL (Supabase blocks direct `delete from storage.objects`
and it wouldn't remove the bytes anyway). Two choices:
- **A. client first (recommended):** `runner.deleteAccount` (`src/sync/runner.ts:190`) first
  deletes every file in the account's folder through the storage API (owner `delete` policy),
  then calls `delete_account()`. `delete_account()` gains a guard at the top:
  ```sql
  if exists (select 1 from storage.objects o where o.bucket_id = 'progress-photos' and split_part(o.name, '/', 1) = auth.uid()::text) then
    raise exception 'delete your photos first' using errcode = '55000';
  end if;
  ```
  so the app path can't leave orphans: if the file deletion was cut short, the account call
  refuses and the sheet says "some photos couldn't be deleted. try again." (retrying lists the
  folder again). Listing: `storage.from('progress-photos').list(uid, { limit: 1000 })` returns
  the photo folders; remove `full.jpg` and `thumb.jpg` under each (batches of 100). The metadata
  rows go with the account (`delete from public.account_records …`, line 396).
- **B. edge function** `delete-account`: verifies the JWT, deletes the folder with the service
  role, then the account. Handles a phone that dies mid-way, but adds the repo's first edge
  function (deploy step, secrets, tests outside PGlite). Not needed while A's guard holds.
- either way: an account removed outside the app (dashboard, SQL editor) leaves files. README
  gets an "orphaned photos" query for the operator: objects in the bucket whose first path part
  isn't in `auth.users`.

### single photo deletion
`deletePhoto(id)` sets `deletedAt` (standard soft delete, syncs as a deletion marker) and drops
its `photoFiles` rows in one transaction. The sync run's photo step removes both storage objects
for every local `progressPhotos` row with `deletedAt` and a `filesRemoved` local note missing
(kept in a phone-scope setting `photos.removed:<id>`), idempotently (removing a missing object
isn't an error). Any of the account's phones may do it; the deletion marker reaching the server
also removes trainer access at once (`can_read_photo` checks `deletedAt`) even before the bytes
go. Deleting offline: the files go on the next sync run with a connection.

## sync (`src/sync/`)
A new **photo step** in the sync run, after the account records sync (`runner.ts:83`), only
when signed in and online, in `src/sync/photos.ts` (new; lazy-loaded like `backup.ts` so the
storage client isn't in the main bundle):
1. **uploads first, for pending files.** For each `photoFiles` row with `pending`, upload
   `photoPath(user, id, size)` with `contentType: 'image/jpeg'`, `upsert: false`; "already
   exists" (409) counts as done. Then clear `pending`. Upload order: thumb, then full.
2. **metadata waits for its files.** The account replicator must not push a `progressPhotos`
   record whose files are still `pending`, or another phone would pull a record it can't show.
   `RecordSet` (`src/sync/replicator.ts`) gains an optional `holdBack?: (kind, row) => Promise<boolean>`
   consulted when collecting dirty rows; `accountRecordSet` (`src/sync/account.ts:17`) sets it
   for `progressPhotos`. To make "upload, then push" one run, the photo upload half runs
   **before** `syncAccount` and the rest after it. A held-back record counts as waiting on the
   storage line ("2 photos waiting to upload").
3. **removals** for deleted records (above).
4. **thumbnail prefetch**: for each live record without a `thumb` file here, `download()` it
   (authenticated fetch with the user's JWT: no URL is created at all) and store it. At most 20
   a run, so a new phone fills in over a few runs instead of stalling one.
- a failure in the photo step doesn't fail the run (the rest of sync is more important); it's
  retried next run and shown on the sync status as "photos: couldn't upload, will retry".
- reads of full images happen on demand in the UI through `src/sync/photos.ts`'s
  `fetchPhoto(path)` = `download()`; the result is stored in `photoFiles` for own photos only.
- **signed URLs:** not used for display. `download()` sends the session token in a header, so
  there's no bearer link to leak through logs, history, the clipboard or a screenshot of the
  network tab. If a future feature needs a link (an `<img src>` outside the app), it must use
  `createSignedUrl(path, 60)` (60 s), fetched at once and never stored or shown. The CSP already
  matches this: `img-src 'self' data: blob:` (`vite.config.ts:26`) lets the app show object URLs
  and refuses remote image URLs, and storage downloads go through `connect-src`, which lists the
  Supabase origin (line 28).
- the service worker's precache (`vite.config.ts:147`, `globPatterns`) only covers the app's
  own files; no runtime caching of Supabase responses, so photos never land in Cache Storage.
  Keep it that way (a test asserts no `runtimeCaching` matches the storage path).
- **trainer view** (`src/sync/trainerView.ts`): `TrainerServer.sharedPhotos(space)` and
  `TrainerServer.photo(path)`; `trainerView().photos(space)` checks each row with
  `isValidAccountRecord('progressPhotos', …)` and that `path` matches
  `<uuid>/<row.id>` (never a path the server made up for another folder). Images are turned into
  object URLs held in component state and `URL.revokeObjectURL`ed on unmount; nothing is written
  to Dexie on a trainer's phone.

### local-only builds (`syncConfigured()` false, `src/sync/config.ts`)
- `+ photo` works; files are stored with no `pending` mark and never evicted; no photo step
  runs (the runner never starts without Supabase).
- the local-only caption, and the cap the same.
- if the build later gains Supabase and the person signs in: existing local photos' records are
  dirty account records like any other (they push on the first run), and their files are
  marked `pending` by a one-off "adopt local photos" pass in the photo step when it finds a
  record with files but no upload note. Signing in on a phone that already has an account's
  photos from a local-only past is the same path.

## backups (phase 24) and other exports
- **photos are excluded from backups.** `buildBackup` (`src/domain/backup.ts:62`) and
  `parseBackup` (line 337) use `BACKUP_ACCOUNT_KINDS`, so neither the metadata nor the files are
  in the file. A backup that somehow has `progressPhotos` rows (hand-edited, a future version)
  skips them as an unknown kind. `serverSnapshot` in `src/sync/backup.ts` doesn't pull them.
- why: a backup is an unencrypted file the person saves "wherever they choose" (privacy policy);
  putting body photos into it would move the most sensitive data out of the account's control
  every time someone backs up their training. Metadata alone would restore records whose files
  may no longer exist (after an account deletion), i.e. a grid of "missing" tiles. The size
  (up to ~80 MB base64) would also break `MAX_FILE_BYTES` (64 MB, `backup.ts:235`).
- restore therefore never touches photos; restoring into a new account starts with none.
- the program export (`src/db/io.ts`) has only space records: unaffected. The CSV export of sets:
  unaffected.
- the Sync tab says "photos aren't in backups"; the privacy policy says it too.

## edge cases
- **two phones**: photo added on A offline; B syncs before A comes online → B doesn't see it yet
  (record held back on A). A comes online: upload, push; B pulls the record, prefetches the
  thumb. B opens it before the thumb arrives → spinner, then image (or "offline").
- **record without files** (a modified client, or a file lost): tile "missing"; full view offers
  delete. Never retried more than once per run.
- **files without a record** (record push refused, or deleted on another phone before upload
  finished): the photo step on the phone that has them deletes stray files under its folder
  older than a day whose id has no live record — only within the account's own folder, by name.
- **deleted on B while A edits it offline** (changes pose): last write wins on the record, so
  A's later `updatedAt` could bring the record back without `deletedAt` while the files are gone.
  `updatePhoto` on a record whose files are gone (download 404) shows "missing" with delete;
  better: the replicator treats a pulled `deletedAt` as final for `progressPhotos` (open
  question 7).
- **unshare**: a client unmarks a photo or turns sharing off → the trainer's next `download()`
  is refused; an image already on the trainer's screen stays until they leave that screen. The
  client copy says "they can't open it from now on" (not "it's gone from their phone").
- **leave / removed / space deleted**: the `body_shares` row goes (existing functions), so does
  access. The client's per-photo marks stay; joining a new trainer doesn't expose them until the
  client turns on sharing with that trainer (marks are honored only together with a live
  `photos` flag for that space). The share sheet warns when turning sharing on: "{n} photos are
  already marked to show; they'll be visible to {trainer}" with a "start with none" option that
  clears the marks.
- **client of two trainers**: a marked photo is visible to both if both get photo sharing (data
  model note; the checkbox says "your trainers").
- **the trainer is also a client of the same person** (two accounts, two spaces): separate
  `body_shares` rows, separate flags; nothing special.
- **cap**: 200 counted on live records on this phone; a sync can bring it over (two phones
  adding offline): then `+ photo` is disabled until under; the storage insert check refuses the
  401st file, the upload step shows "photo limit reached on the server", the record stays held
  back and the tile says "not uploaded: limit reached".
- **date in the future / far past**: `max=today` on the input; validation only checks the date
  format, like `bodyEntries`.
- **huge or odd images**: panoramas (12000×2000) fit within 1600 on the long edge → 1600×267;
  fine. Images under 1600 aren't upscaled. A PNG screenshot becomes JPEG. Animated images: first
  frame.
- **orientation**: EXIF orientation applied by `createImageBitmap`; the stored file has none.
  Old browsers ignoring `imageOrientation` would store a sideways photo; the preview in step 2
  shows exactly what's stored, so the person sees it (and the phone's editor can fix it).
- **storage eviction on iOS** (not on the home screen): thumbs/full cache come back from the
  server; `pending` files lost before upload are gone — the record then has no files anywhere
  and shows "missing". Mitigated by `persist()`, the home-screen hint, and uploading on the next
  run (usually seconds later).
- **switching spaces**: photos don't change (account records); the trainer's `ClientPhotos`
  section is only for a client's space seen as trainer.
- **sign-out**: `clearAccount` empties `photoFiles`; unpushed photos were pushed first by
  `signOut` (`runner.ts:182`, `syncNow()` before signing out) — make that push include the photo
  upload half, and warn in the sign-out confirm when photos are still pending.
- **themes / contrast**: images aren't themed; frames and pills use tokens.

## security
The threat model for this data is mostly *other people*: a trainer seeing more than the client
chose, anyone with a leaked link, someone else's account, a lost phone, and metadata the person
didn't know was in the file.

what's protected, and how:
- **location and device metadata**: the original file never leaves `photoProcess.ts`; only a
  canvas re-encode is stored or uploaded, and `hasExif` refuses anything with an APP1/XMP
  segment. Tested with a fixture JPEG carrying GPS tags.
- **other accounts**: the bucket is private; reads need `can_read_photo` (owner, or a trainer
  with a live share of a marked photo); writes need the caller's own folder and a well-formed
  name; no update; deletes only own folder. Object names are uuids, but nothing relies on them
  being unguessable.
- **trainer over-reach**: sharing is opt-in twice (per trainer, per photo), checked live in SQL on
  every file read and on every `shared_photos` call; leaving/removal/space deletion ends it in
  the same transaction that removes membership. A trainer can't write the client's account
  records (`push_account_records` only writes `auth.uid()`'s rows), so can't mark photos shared.
- **links**: no public URLs; display uses authenticated downloads; any future signed URL is
  ≤60 s and never persisted. Nothing photo-related goes in a URL query string; routes use the
  record id only (`#/progress/photo/<id>`), which reveals nothing without the account.
- **the trainer's phone**: no IndexedDB, Cache Storage or service-worker copies; object URLs are
  revoked on unmount.
- **the owner's phone**: photos are in IndexedDB, like the rest of the data, protected by the
  phone's lock and the browser's per-origin isolation. Sign-out and account deletion clear them.
- **uploads as an attack vector**: only `image/jpeg` ≤600 KB accepted by the bucket. Downloaded
  bytes are only ever shown via `<img src=blob:…>`; never injected as HTML. Pulled metadata is
  checked by `isValidAccountRecord` like every account record.
- **XSS** would expose photos like everything else; the CSP (`vite.config.ts`) is what limits
  that, and this phase doesn't loosen it (no new `img-src` origin).
- **budget abuse**: per-account file cap in the insert policy, per-file size in the bucket.
- **deletion**: single photos are removed from storage, not just marked; account deletion
  refuses while any file remains.

what this doesn't protect against (say so in the privacy policy, plainly):
- the operator (whoever runs the Supabase project) can technically read the bucket with the
  service role. End-to-end encryption would fix that but makes trainer sharing a key-exchange
  problem and recovery on a new phone a passphrase problem; out of scope, open question 8.
- a trainer who can see a photo can screenshot it.
- Supabase's own backups may keep deleted files for their retention window (the policy already
  says "provider backups and logs may keep traces for a short time").

## privacy policy (`src/legal/privacy.html`)
- "What we store": a new item after check-ins:
  "**Progress photos, if you take them:** each photo you add, resized and saved as a new image
  without the location or camera details your phone attached to the original, the day it shows
  and the pose you picked (front, side or back). These are your most sensitive data: they're
  private to your account, stored in a private storage area that only your account can read,
  and shown to a trainer only photo by photo, if you choose (see below)."
- "Trainer and client links": "…which trainers you share your body weight, check-ins or progress
  photos with."
- "Where it's kept": "Photos are kept on your device and, when you're signed in, in our private
  file storage (Supabase Storage). They aren't included in backups (account → back up)."; the
  backup paragraph's list doesn't mention photos, and gains "Progress photos aren't included."
- "Who can see it" → your trainer: "They see a progress photo only if you turn on **share
  progress photos** for that trainer and choose that photo. Turning sharing off, unchoosing a
  photo, leaving the trainer or being removed stops them opening it; we can't remove a copy
  they've already saved, for example with a screenshot."
- "Service providers" → Supabase: "database, file storage for progress photos, and sign-in."
- "Keeping and deleting your data": account deletion "…check-ins, progress photos, settings…";
  "Deleting a photo removes it from your devices and our storage."
- note the operator access line from the security section.

## files to touch
- `src/domain/types.ts`: `Pose`, `POSES`, `ProgressPhoto`.
- `src/domain/checks.ts`: `UUID`.
- `src/domain/kinds.ts` (+ test): `progressPhotos` account kind, `backup` flag, `BACKUP_ACCOUNT_KINDS`.
- `src/domain/photos.ts` (+ test): limits, `fitWithin`, `photoPath`, `nextPose`, `byDate`,
  `compareDefaults`, `weeksApart`, `nearWeighIn`, `exifDate`, `hasExif`.
- `src/domain/backup.ts` (+ test): use `BACKUP_ACCOUNT_KINDS`.
- `src/db/db.ts`: version 10, `photoFiles` (not in `TABLES`).
- `src/db/photos.ts` (+ test): add/update/delete/list, files, `trimCache`.
- `src/sync/spaceLifecycle.ts`: `clearAccount` clears `photoFiles`; `photos.` keys in `SETTINGS`.
- `src/sync/replicator.ts`, `src/sync/account.ts`: `holdBack`.
- `src/sync/photos.ts` (+ test, new, lazy): upload, removal, prefetch, adopt, `fetchPhoto`.
- `src/sync/runner.ts`: photo step around `syncAccount`; `deleteAccount` deletes files first;
  `signOut` waits for uploads.
- `src/sync/supabase.ts`: storage calls, `setPhotoShare`, `myPhotoShares`, `sharedPhotos`.
- `src/sync/status.ts`: `photoShares`, photo waiting count.
- `src/sync/trainerView.ts` (+ test): `photos(space)`, `photo(path)`.
- `src/sync/backup.ts`: account kinds for the snapshot from `BACKUP_ACCOUNT_KINDS`.
- `src/ui/photoProcess.ts`: decode, resize, encode, EXIF assert.
- `src/ui/components/Photos.tsx`: `MyPhotos`, `ClientPhotos`, `AddPhotoSheet`, grid, tiles.
- `src/ui/screens/PhotoView.tsx`, `src/ui/screens/PhotoCompare.tsx` (new); `src/ui/router.ts` routes.
- `src/ui/screens/Progress.tsx`: photos section.
- `src/ui/screens/Sync.tsx`: photo share checkbox, delete-account text/progress, backup line,
  storage line.
- `supabase/schema.sql`: kind lists, bucket, helpers, storage policies, `body_shares.photos`,
  `set_share`, three share functions, `delete_account` guard, grants.
- `src/sync/schema.test.ts` and PGlite tests (see tests).
- `src/legal/privacy.html`; `README.md` (bucket is created by `schema.sql`; orphan query;
  storage budget).
- `e2e/photos.spec.ts`.

## tests
unit (vitest):
- photos (domain): `fitWithin` never upscales, keeps aspect, rounds to whole px; `photoPath`;
  `nextPose` sequence; `byDate` grouping/order and pose filter; `compareDefaults` (none, one,
  many; oldest vs newest); `weeksApart`; `nearWeighIn` ±3 days, closest wins; `exifDate` on
  fixtures (with/without tag, truncated, not a JPEG → undefined); `hasExif` true for a fixture
  with GPS, false for a canvas-encoded fixture.
- kinds/validate: accepts a well-formed record; rejects a non-uuid id (`../x`), unknown pose,
  `width: 0`, `bytes` over the max, `shared: 'yes'`.
- backup: a phone snapshot with photo records has none in the file; `parseBackup` skips
  `progressPhotos` rows as unknown; round trip unchanged otherwise.
- db/photos: add writes record + both files in one transaction (fail one → nothing written);
  delete soft-deletes and drops files; `trimCache` keeps pending and thumbs, evicts LRU full
  images beyond 30/12 MB; cap refuses the 201st.
- spaceLifecycle: `forget()` empties `photoFiles`; a space switch doesn't.
- sync/photos (fake storage): upload order and 409 idempotency; record held back while pending,
  pushed in the same run after upload; removal of deleted records' files once; prefetch ≤20 a
  run; a failing upload doesn't fail the run; adopt local photos after first sign-in.
- trainerView: drops rows whose `path` doesn't match `<uuid>/<id>`, invalid records; object URLs
  revoked (component test).
- photoProcess (browser test in playwright, since jsdom has no canvas): a 4000×3000 JPEG with
  GPS EXIF and orientation 6 → stored full is 1200×1600, upright, no EXIF, under the target.

sync (PGlite, ADR 0001 — storage tables mocked by a minimal `storage.objects`/`storage.buckets`
schema in the test setup, since PGlite has no Supabase storage):
- `push_account_records` accepts `progressPhotos`.
- `can_read_photo`: owner yes; another account no; the trainer no until `photos` flag **and**
  `shared` mark; yes with both; no after unmark, flag off, `leave_space`, `remove_client`,
  `delete_space`, record soft-deleted; a trainer of a *different* space of the same client no;
  malformed names no.
- insert policy: own folder only, name shape enforced, 401st file refused.
- `shared_photos`: same matrix; non-trainer caller raises 42501.
- `set_share('photos')`: row created/updated; the row disappears when all flags are off; an
  existing weight-only row doesn't gain photos.
- `delete_account` raises 55000 while a file exists in the folder, succeeds after.

e2e (playwright, 390×844, synthetic images generated in the test, never `local-assets/`):
- `photos.spec.ts` (local): add three photos (front, side, back preselected in turn) with a
  fixed `page.clock`; grid shows one date row; compare shows oldest vs newest front; delete one
  → confirm → gone; offline (`context.setOffline(true)`) the grid still shows thumbnails.
- with the sync test server: photo added on phone A appears on phone B; client marks one of two
  photos and turns sharing on → trainer sees exactly one; client turns sharing off → trainer's
  section shows "doesn't share"; delete account removes the files (test server's storage empty).

## open questions
1. **Can trainers ever see photos?** (plan open decision 1) **Recommend yes, but only photos the
   client marks**, and only for trainers they turned photo sharing on for: two opt-ins, both off
   by default. An all-or-nothing per-trainer switch is simpler but means one tap exposes every
   past photo, which is the wrong failure mode for this data. Alternative if the owner prefers
   simple: per-trainer switch only, and the plan's text changes to say so.
2. **Cap and budget.** 200 photos × ~370 KB (full + thumb) ≈ 74 MB per account; the free plan's
   1 GB holds ~13 accounts at the cap, or ~2,700 photos in total. **Recommend**: keep 200 per
   account as the plan says (it's a ceiling few reach: one set of three every four weeks is ~40 a
   year), target 350 KB, and add a budget alarm (README: the storage usage query) — revisit with
   a paid plan or a lower `FULL_EDGE` (1280px ≈ 220 KB) if usage grows. Should the cap be lower
   (e.g. 100) on the free plan?
3. **One `shared` mark vs per-trainer marks.** Recommend one mark (see data model); per-trainer
   only if clients with two trainers turn out to be common.
4. **Photos in backups.** Recommend excluded (see "backups"). If the owner wants a way out of
   the app, a separate "download my photos" zip (explicit, per tap, with a warning) is a better
   fit than mixing them into the backup file. Also a GDPR-style data export request would need
   it eventually.
5. **Ghost overlay camera.** A `getUserMedia` screen with the last photo faded over the preview
   makes photos comparable; costs a camera permission prompt and our own camera UI (iOS PWAs
   have had camera-permission quirks in standalone mode). Recommend a later phase.
6. **Faces.** Many apps crop or let the user blur the face. Recommend not in v1 (the photos are
   private by default), and revisit with the sharing feedback.
7. **Deletion wins.** Should a pulled `deletedAt` on `progressPhotos` be final (no resurrection
   by a later edit from an offline phone)? Recommend yes, a small replicator rule per kind, since
   the files are gone and a resurrected record can't be shown.
8. **End-to-end encryption.** Out of scope; worth stating in the policy that the operator could
   technically access files. Revisit if the app ever hosts other people's clients at scale.
9. **Edge function for account deletion** (option B) instead of client-first with a guard.
   Recommend A now; B if deletions start failing in the field.

## glossary (proposed terms, for `GLOSSARY.md`)
- **Progress photo**: a photo of the lifter's body on a day, tagged front, side or back. An
  account record (its metadata); the image is two files (full and thumbnail) in private storage
  and on the phone, never in a backup. _Avoid_: picture, selfie, body shot.
- **Pose**: which way a progress photo faces: front, side or back. _Avoid_: angle, view.
- **Photo share** (with a trainer): the client's third share flag for a trainer, plus each
  photo's own "shared" mark; the trainer sees a photo only with both. _Avoid_: public, visible.
- **Compare** (photos): two progress photos of one pose side by side, by date. _Avoid_: before
  and after (it's any two dates).
- the **Account records** entry gains "progress photos (their metadata)", and the **Share**
  entry gains "progress photos, photo by photo".

## suggested slices
1. **local photos**: kind (unsynced use), Dexie v10, `photoProcess.ts` with the EXIF assert,
   domain `photos.ts`, progress section, add sheet, photo view, delete, compare; local-only
   caption; backup exclusion. Shippable for local-only builds and as a signed-in preview with
   upload off (feature flag).
2. **sync and storage**: schema kind lists, bucket, helpers, owner policies, photo step
   (upload/hold back/removal/prefetch/adopt), cache budget, `delete_account` guard and
   client-first deletion, sign-out wait, PGlite tests, privacy policy (owner-only wording).
3. **trainer sharing**: `body_shares.photos`, `set_share`, `shared_photos`, `can_read_photo`
   trainer branch, account-tab checkbox, per-photo mark, `ClientPhotos`, trainer view, the PGlite
   access matrix, privacy policy sharing wording, e2e sharing test.
