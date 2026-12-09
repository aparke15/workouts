# phase 35: push notifications

## goal
Let the app tap the lifter on the shoulder when it matters, without opening it: a training day
going by with nothing logged, a new program from the trainer, a reply to a workout note, a weekly
check-in still to do. Each kind is opt-in, quiet at night, and only on phones that asked for it.
It's the first thing the app does with nobody holding the phone, so it has to stay small, cheap
to run on free tiers, and honest about what iPhones allow.

Listed under "later, maybe" (`workouts-plan.md`, optional item 35). It doesn't clash with a
non-goal (`## non-goals`: social, videos, calories, native apps, wearables), but it is the first
feature that needs a server process of our own (a sender), where today Supabase only stores and
checks what phones push. That cost is the main thing for the owner to weigh (open question 1).

## what iPhones allow (December 2026)
Researched for this spec; recheck before building, Apple changes this with little notice.
- **Home-screen app only.** Web push came in iOS/iPadOS 16.4 (March 2023) and works only in a
  web app added to the home screen, never in a Safari tab. Since iOS 26, "add to home screen"
  opens a site as a web app by default, which helps; there is still no install prompt, so the app
  has to tell people how (`navigator.standalone` / `matchMedia('(display-mode: standalone)')`).
- **Permission only from a tap.** `Notification.requestPermission()` /
  `pushManager.subscribe()` must run inside a user gesture's handler; called on load it is denied
  without asking. One ask: after a "Don't allow" the app can't ask again; the person has to change
  it in iOS Settings → Notifications → workout guy.
- **No silent push.** `subscribe({ userVisibleOnly: true })` is required, and every push must
  show a notification. Safari revokes the subscription of an app whose push handler shows
  nothing (a few misses). So the server can't wake the phone to sync, and the phone can't decide
  in the background "already trained today, stay quiet": **every decision to notify is the
  server's**, made from what has synced.
- **No local scheduling.** Notification Triggers (scheduling a notification from the page) was
  abandoned; nothing runs on a timer when the app is closed. A local-only build can't remind.
- **Declarative Web Push** (iOS/iPadOS 18.4+, Safari 18.4 on macOS): a push whose JSON body has
  `"web_push": 8030` and a `notification` object is shown by the OS without starting the service
  worker, so it still works when iOS has evicted the worker. Chrome, Edge and Firefox don't
  support it (as of late 2026) and hand the same JSON to the worker's `push` handler, which can
  show it. So one payload shape works everywhere: declarative on new iPhones, worker elsewhere.
- **App badge** (`navigator.setAppBadge`) works once notifications are allowed. Not used here
  (open question 6).
- **Storage eviction.** iOS can clear a home-screen app's storage after weeks unused (the reason
  for phase 24's nudge). The push subscription usually survives in the OS, but the app may lose
  its own record that it subscribed; the app re-reads `pushManager.getSubscription()` on every
  open and re-saves it (below). `pushsubscriptionchange` isn't fired by Safari; don't rely on it.
- **EU.** Apple briefly removed home-screen web apps in the EU in iOS 17.4 betas and reversed it
  before release (March 2024); web push works there as elsewhere.
- **Android Chrome, desktop Chrome/Edge/Firefox** all support the standard Web Push API, in a tab
  or installed. Firefox and Chrome also need the gesture for the permission prompt.
- iOS 27 (September 2026) added nothing for home-screen web apps.

## scope
in:
- five notification types (all off until turned on, per account):
  1. **training reminder**: on the weekdays you pick, at the time you pick, if nothing was logged
     that day (local time) and you have an active program.
  2. **new program**: a trainer made a program live in your client space (assigned, or a draft
     finished there).
  3. **note reply**: a trainer replied to (or changed their reply to) one of your workout notes.
  4. **check-in due**: you're a client in a trainer's space and this week has no check-in by the
     day/time you pick.
  5. **backup nudge**: this phone hasn't synced for 30 days (phase 24's rule, from the server's
     side). See open question 4: recommend shipping it last, or not at all.
- per-device push subscriptions (each phone or browser asks and subscribes on its own; the types
  you chose follow the account).
- quiet hours (default 21:00–08:00) in the device's own time zone.
- a sender: Supabase `pg_cron` decides what's due every 5 minutes and queues it; a Supabase Edge
  Function sends the queue (VAPID, RFC 8291 encryption). Database triggers queue the trainer events.
- service worker push and click handling (vite-plugin-pwa moves from `generateSW` to
  `injectManifest`).
- a "notifications" card on the account tab; a one-time offer card after the first finished
  workout on a home-screen iPhone (never a prompt out of the blue).
- privacy policy: subscriptions, time zone, reminder times, push providers.

out (non-goals):
- local-only builds (`syncConfigured()` false, `src/sync/config.ts`) and signed-out phones get
  nothing: the card is hidden. There is no server to send and no way to schedule on the phone.
- notifications to trainers (a client finished a workout, wrote a note, checked in, stalled).
  Same machinery, but it's a trainer feature with its own volume questions; open question 5.
- a "scheduled date" for program days. Programs are weeks and days in order with no calendar
  dates (`Program`, `Day` in `src/domain/types.ts`), so "a planned day not started by a set time"
  becomes "a training weekday with nothing logged by the reminder time". See open question 2.
- rest timer alerts from the background (phase 36, lock-screen rest timer, owns that; a server
  push is the wrong tool for a 90-second timer).
- messaging (phase 37), emails, SMS, digest notifications, per-program reminder schedules.
- action buttons on notifications ("snooze", "log it"): iOS doesn't show web push actions.

## user stories
- as a lifter, I turn on "training reminder" for mon wed fri at 6 pm; on a Wednesday when I've
  logged nothing by 6 pm my phone says so; on a Wednesday I trained at 7 am it stays quiet.
- as a client, my phone tells me when my trainer gives me a new program, and tapping it opens
  that program's week in the trainer's space, even if the app was showing my own space.
- as a client, I get "your trainer replied to your note on bench press" and the tap opens that
  exercise's week with the reply under my note.
- as a client, on Saturday at 10 am I get "how was this week? check in for your trainer" if I
  haven't; never if I already did.
- as someone with an iPhone and an iPad, I turn notifications on on the iPhone only; the iPad
  never buzzes. My choice of types follows me to a new phone, but the new phone asks again.
- as a lifter, nothing buzzes between 9 pm and 8 am; a reply that comes in at 11 pm shows at 8.
- as anyone in a Safari tab on iPhone, I see how to add the app to the home screen instead of a
  switch that can't work.

## ux
All at 390px, thumb zone, theme tokens only (`text-dim`, `border-line`, `bg-panel` …), lowercase
copy like the rest of the app.

**account tab** (`src/ui/screens/Sync.tsx`, beside `AccountSettingsCard`, signed in only)
A new `NotificationsCard` (`src/ui/components/Notifications.tsx`), its own section under settings
("notifications"). What it shows depends on this device's state (`pushState()`, below):
- `unsupported` (no `PushManager` / `serviceWorker`): "this browser can't show notifications."
- `needs-install` (iOS, not standalone): "on iPhone, notifications work from the home screen:
  share → add to home screen, then open it from there." No switch.
- `denied`: "notifications are blocked for this app. turn them on in settings → notifications →
  workout guy (or your browser's site settings)." No switch: the API can't re-ask.
- `off` (permission default or granted, no subscription): a button "turn on for this phone".
  The tap calls `subscribe()` directly in the handler (the gesture rule); on success, a toast
  "notifications on for this phone".
- `on`: "on for this phone" with a text button "turn off for this phone" (unsubscribes and
  deletes the server row; no confirm, it's undoable by turning it on again).

Then, always shown when signed in (the choices are the account's, so a phone with push off can
still set them for the others): the types, each a checkbox row like `PerSideField` rows, ≥44px:
- "training reminder": when checked, a row of seven weekday chips (s m t w t f s, `aria-pressed`,
  `h-11 min-w-11`, labels "sunday" … for VoiceOver) and a time picker (`<input type="time">`,
  15-minute steps). Default when first checked: the weekdays you trained most in the last 4 weeks
  (from `trainingByDay`, `src/domain/calendar.ts`; none → mon wed fri), 6:00 pm.
  Hint: "only if nothing is logged that day."
- "new program from my trainer" and "replies to my notes": shown only to someone who is a client
  somewhere (`SpaceInfo.role === 'client'` in any space, `src/sync/status.ts`).
- "weekly check-in": clients only; a weekday chip row (single choice, default saturday) and the
  same time picker (default 10:00 am). Hint: "only if you haven't checked in that week."
- "backup reminder" (if shipped, open question 4): no options; hint "if this phone hasn't synced
  in 30 days."
- "quiet hours": two time pickers, default 9:00 pm – 8:00 am; "nothing is sent in between; it
  waits until they end (reminders that would land in them are skipped)."
- A line under all of it: "times are this phone's time zone (America/Chicago)." from
  `Intl.DateTimeFormat().resolvedOptions().timeZone`.
- "send a test" text button when `on`: queues a test push to this device only (rate limited,
  below). Useful because iOS delivery is otherwise hard to check.

Every change saves straight to `AccountSettings.notify` (`updateAccountSettings`,
`src/db/account.ts`) like the other settings. Nothing is checked by default (opt-in per type).

**offer card** (workout tab, `Today.tsx`, beside `BackupNudge` / `CheckInCard`)
Shown once per device, after the first finished workout, when sync is on, signed in, state is
`off` (not `denied`, not `needs-install`), and the account has no type checked yet: "want a
reminder on training days?" with "set up" (goes to account → notifications, `#/account/notify`)
and "no thanks" (hides it for good on this phone; a local setting, like the backup snooze in
`src/db/backup.ts`). It never calls `subscribe()` itself: the ask happens on the account tab,
where the person sees what they're agreeing to. Not shown during a workout.

**tapping a notification**
Opens (or focuses) the app at the payload's `route`. If the payload's `space` is not the space
showing, the app switches first (`switchSpace`, `src/sync/runner.ts:240`), then navigates.
- training reminder → `#/today`
- new program → `#/today/<programId>/1`
- note reply → `#/log/<exerciseId>/<week>`
- check-in due → `#/today` (the `CheckInCard` is at the top; open question 7 on opening its sheet)
- backup → `#/account/backup` (the existing back-up sheet route, `src/ui/router.ts`)
A space the person has since left: the app shows its normal "not a member" fallback (today's
route, own space) and a toast "that space isn't on this account any more".

**copy** (title / body; no data beyond what's shown):
- training reminder: "workout guy" / "training day: nothing logged yet today."
- new program: "new program" / "your trainer gave you <program name>."
- note reply: "your trainer replied" / "on your <exercise name> note, week 3."
- check-in: "weekly check-in" / "how was this week? ten seconds for your trainer."
- backup: "back up your training" / "this phone hasn't synced in 30 days."
- test: "workout guy" / "notifications work on this phone."
Program and exercise names are the only record content in a push (open question 3).

## data model
### account records (synced, `src/domain/types.ts`)
One new optional field on `AccountSettings`; no new record kind, no Dexie version bump. It follows
the account to every phone like `theme` or `plates`, and the server reads it to decide what to send.
```ts
export type Weekday = 0 | 1 | 2 | 3 | 4 | 5 | 6; // 0 = sunday, like Date#getDay
/** "HH:MM", 24-hour, local to the device that receives it; minutes a multiple of 15. */
export type ClockTime = string;
export interface NotifySettings {
  /** Training reminder: on these weekdays at `at`, if nothing was logged that day. */
  training?: { days: Weekday[]; at: ClockTime };
  /** New program made live in a client space. */
  program?: boolean;
  /** A trainer's reply to one of my workout notes. */
  noteReply?: boolean;
  /** Weekly check-in due (clients only). */
  checkIn?: { day: Weekday; at: ClockTime };
  /** This phone hasn't synced for 30 days (open question 4). */
  backup?: boolean;
  /** Nothing is sent from `from` to `to` (may wrap midnight). Default 21:00–08:00. */
  quiet?: { from: ClockTime; to: ClockTime };
}
interface AccountSettings { …; /** Push notification choices; missing = every type off. */ notify?: NotifySettings }
```
validation (`src/domain/kinds.ts`, `accountSettings.check`):
`opt(d['notify'], notifyCheck)` where `notifyCheck` = object; `training`: `days` an array of 1–7
distinct ints 0–6, `at` matching `/^([01]\d|2[0-3]):(00|15|30|45)$/`; `program`, `noteReply`,
`backup` booleans; `checkIn`: `day` int 0–6, `at` as above; `quiet`: two times, `from !== to`.
An old app ignores the field (its check doesn't look at it) and `updateAccountSettings` patches
rather than replaces, so an old phone keeps it when saving another setting.

### device state (Dexie `settings` table, never synced)
- `notify.offerDismissed`: the offer card's "no thanks".
- `notify.endpoint`: the endpoint last saved to the server, to notice a changed subscription.
Both are about this phone (like the backup snooze, `src/sync/spaceLifecycle.ts:33`), so switching
spaces keeps them and signing out clears them with the rest.

### server-only (not records, not synced, not in backups)
A push subscription is a device's address at a push service, not training data: it isn't a record
kind, doesn't go through the replicator, and isn't exported by phase 24's backup (a restored one
on another phone would be useless and would leak the old phone's address).

## server (supabase/schema.sql)
New section `-- ---------- push notifications ----------` after personal records, same style:
idempotent, every table locked down, writes only through `security definer` functions with
`set search_path = ''`, every update/delete with a `where`.

### tables
```sql
create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  -- The push service URL. Unique: a browser has one per app; re-subscribing on another account moves it.
  endpoint text not null unique check (length(endpoint) <= 1000 and endpoint like 'https://%'),
  p256dh text not null check (length(p256dh) <= 200),
  auth text not null check (length(auth) <= 100),
  -- IANA zone from the device, e.g. 'Europe/Berlin'; checked against pg_timezone_names.
  time_zone text not null,
  -- "iPhone · home screen", for the account card's device list. From the app, at most 60 chars.
  label text not null default '' check (length(label) <= 60),
  -- Which VAPID public key it was made with, so rotating keys can drop old ones.
  key_id text not null,
  created_at timestamptz not null default now(),
  -- Last time this phone checked in (app open/sync), for the backup reminder and for pruning.
  seen_at timestamptz not null default now(),
  failures int not null default 0
);
create index if not exists push_subscriptions_user on public.push_subscriptions (user_id);

create table if not exists public.push_outbox (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users (id) on delete cascade,
  -- One device (test, backup) or null for every device of the user.
  subscription_id uuid references public.push_subscriptions (id) on delete cascade,
  type text not null check (type in ('training', 'program', 'noteReply', 'checkIn', 'backup', 'test')),
  -- The same event queued twice is one row: 'noteReply:<space>:<reply id>', 'training:<sub>:2026-12-09'.
  dedupe_key text not null unique,
  payload jsonb not null check (octet_length(payload::text) <= 2000),
  -- Not before (quiet hours, or a trainer event made at night).
  due_at timestamptz not null default now(),
  -- Dropped after this (a reminder for today is useless tomorrow).
  expires_at timestamptz not null,
  attempts int not null default 0,
  sent_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists push_outbox_due on public.push_outbox (due_at) where sent_at is null;
```
RLS on both; `revoke all … from anon, authenticated`; one policy: `"owners read their
subscriptions"` `for select using (user_id = auth.uid())` (so the card can list devices). The
outbox is never readable by app users; only the sender (service role) reads it.

### functions the app calls
- `save_push_subscription(p_endpoint, p_p256dh, p_auth, p_time_zone, p_label, p_key_id)`: checks
  sign-in, lengths, `https://` and that the host is one of the known push services
  (`web.push.apple.com`, `fcm.googleapis.com`, `updates.push.services.mozilla.com`, `*.notify.windows.com`;
  a list in the function, so a phone can't make the server POST to an arbitrary URL), and the zone
  in `pg_timezone_names`. Upserts on `endpoint` (taking it over from another account if the same
  browser signs in as someone else), sets `seen_at = now()`, `failures = 0`. At most 10 per
  account: the oldest `seen_at` goes when an 11th arrives.
- `delete_push_subscription(p_endpoint)`: deletes the caller's row with that endpoint.
- `touch_push_subscription(p_endpoint, p_time_zone)`: updates `seen_at` and `time_zone` of the
  caller's row (called after a successful sync at most once an hour per phone, `src/sync/runner.ts`).
  Returns false when the row is gone (pruned, or a key rotation), so the app re-saves.
- `send_test_push(p_endpoint)`: queues a `test` for that device; at most 5 an hour per account.
- `delete_account()` (~line 365): add `delete from public.push_subscriptions p where p.user_id =
  auth.uid();` and the same for `push_outbox`, beside the account_records line ("go with the
  login (cascade), but say so").

### who decides, who sends
Recommend **Supabase all the way** (open question 1 has the Cloudflare alternative):
1. **Trainer events: triggers on `public.records`**, `after insert or update`, `for each row`,
   `when (new.kind in ('noteReplies', 'programs'))`. The trigger function only inserts into
   `push_outbox` (`on conflict (dedupe_key) do nothing`); it never calls out, so a push never slows
   or fails `push_records`.
   - `noteReplies`: when `new.pushed_by` is the space's trainer, the space is not personal, the
     reply is not deleted (`new.data ? 'deletedAt'` false) and its `text` changed
     (`old is null or old.data->>'text' is distinct from new.data->>'text'`): one row per client
     member of the space whose `accountSettings.notify.noteReply` is true. Dedupe key
     `noteReply:<space>:<id>:<new.updated_at / 600000>` so several edits within 10 minutes are
     one push. Payload names the exercise (`records` lookup of `new.data->>'exerciseId'`) and week.
     `due_at` now (the sender applies quiet hours per device); `expires_at` + 3 days.
   - `programs`: when `new.pushed_by` is the trainer, the space is not personal, the program isn't
     a template, draft or deleted, and it was not live before (`old is null or old.data ? 'draft'`):
     a row per client with `notify.program`. Key `program:<space>:<id>`. Assigning
     (`src/sync/assign.ts`) pushes the program record last, so the push lands after everything
     it opens.
   - A client's own writes (`pushed_by` = the client) never notify anyone.
   Reading a member's settings: `select a.data->'notify' from public.account_records a where
   a.user_id = m.user_id and a.kind = 'accountSettings'` (one row per account; its id is fixed).
2. **Reminders: `pg_cron`, every 5 minutes**, `select public.queue_due_pushes(now())`. One SQL
   function, testable with a fixed `p_now`:
   - for each subscription, the device's local time `p_now at time zone s.time_zone`.
   - **training**: the user's `notify.training` has today's weekday, local time is within
     `[at, at + 5 min)`, and nothing logged: no `setLogs` or `workouts` row with `pushed_by` =
     the user and `updated_at` ≥ local midnight (as epoch ms) in any space they're a member of; and
     the user has an active program somewhere (a `programStates` row with `status = 'active'` in
     one of their spaces, or a program with neither state nor `endedAt`). Key
     `training:<sub id>:<local date>`; expires at local midnight.
   - **checkIn**: the user is a client in some non-personal space, weekday and time match, and no
     `checkIns` account record with `weekStart` = that local week's Sunday. Key
     `checkIn:<user>:<weekStart>` (once per week, not per device: devices are woken together);
     expires at the end of that Saturday.
   - **backup**: a subscription with `seen_at` older than 30 days, at most once per 30 days
     (`backup:<sub id>:<seen_at::date>`), at the next local 10:00 outside quiet hours.
   - then `perform net.http_post(<function url>, …)` (pg_net) **only if** anything is due in the
     outbox, so an idle project makes no function calls.
   Indexes: `records (pushed_by, updated_at) where kind in ('setLogs', 'workouts')` for the
   "logged today" check (the existing `records_space_rev` doesn't help it).
3. **Sending: Edge Function `send-push`** (`supabase/functions/send-push/index.ts`, Deno), called
   by pg_net with a shared secret header, and by the trainer triggers' cron tick:
   - claims up to 500 due rows (`update … set attempts = attempts + 1 … where id in (select … for
     update skip locked) returning *`), so overlapping runs don't double-send.
   - for each row × each of the user's subscriptions (or its one `subscription_id`): skip if the
     device is in quiet hours now (`quiet` from the account settings, device zone) and push
     `due_at` to the end of them; otherwise encrypt (RFC 8291, `aes128gcm`) and POST with VAPID
     (RFC 8292, ES256 JWT, `sub: mailto:` the build's contact address), headers `TTL` (seconds to
     `expires_at`), `Urgency: normal` (`high` for nothing), `Topic` = type (so a newer one of the
     same type replaces an undelivered older one on Apple and Mozilla).
   - responses: 201 → `sent_at`; 404/410 → delete the subscription; 413 → log, drop (a bug);
     429/5xx/network → leave unsent, retry next tick, give up after 5 attempts or at `expires_at`.
     A subscription failing 10 times in a row is deleted.
   - deletes sent and expired outbox rows older than 7 days.
   Secrets in Supabase function secrets: `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`, `PUSH_CRON_SECRET`.
   Library: a WebCrypto implementation of RFC 8291/8292 (no Node `crypto`); the npm `web-push`
   package relies on Node APIs. Keep it small and ours, or a vetted Deno-native one (open q. 8).

### payload (encrypted, ≤ 2 KB, one shape for declarative and worker push)
```json
{
  "web_push": 8030,
  "notification": {
    "title": "your trainer replied",
    "body": "on your bench press note, week 3.",
    "navigate": "https://<site>/#/log/<exerciseId>/3",
    "lang": "en", "dir": "ltr", "silent": false,
    "tag": "noteReply"
  },
  "wg": { "v": 1, "type": "noteReply", "space": "<space id>", "route": "#/log/<exerciseId>/3" }
}
```
`navigate` is an absolute URL on this site (declarative push opens it with no worker). The `wg`
part is ours: the worker uses `space` to switch spaces before routing.

### VAPID keys
One P-256 key pair per deployment, made once (`pnpm dlx web-push generate-vapid-keys`, or a
20-line WebCrypto script in `scripts/`). Public key → `VITE_VAPID_PUBLIC_KEY` at build time (like
`VITE_SUPABASE_URL`); private key → function secret only, never in the repo or the bundle.
`key_id` = first 8 chars of the SHA-256 of the public key, saved with each subscription. A build
whose key differs from a stored subscription's `key_id` unsubscribes and re-subscribes on open
(rotation without asking again: permission is per site, not per key). A build without
`VITE_VAPID_PUBLIC_KEY` hides the card, like a build without sync.

### extensions and testing the SQL
`pg_cron` and `pg_net` come with every Supabase project (enable in Database → Extensions). PGlite
(`src/sync/schema.test.ts`, ADR 0001) has neither, so the schema wraps `cron.schedule` and the
`net.http_post` call in `do $$ … if exists (select 1 from pg_extension where extname = 'pg_cron')`
blocks, and `queue_due_pushes(p_now)` stays a plain function the tests call directly.
`records_kind_check` and `account_records_kind_check` don't change.

## app code
`src/domain/notify.ts` (new, pure; also imported by the edge function, so no imports outside `src/domain`)
- `pushState(env): 'unsupported' | 'needs-install' | 'denied' | 'off' | 'on'` from injected facts
  (`hasPushManager`, `isIOS`, `standalone`, `permission`, `subscribed`).
- `inQuiet(local: ClockTime, quiet = DEFAULT_QUIET): boolean` (wraps midnight: 21:00–08:00).
- `quietEnds(now: Date, zone: string, quiet): Date` (next end, DST-safe via `Intl`).
- `isDue(setting, localNow): boolean` for training/check-in (5-minute window), to keep the SQL and
  the tests' idea of "due" in step (the SQL is checked against it in PGlite with the same cases).
- `notificationFor(payload): { title; options: NotificationOptions; url } | undefined`: validates
  the `wg` part (known type, route starting `#/`, same-origin `navigate`), else undefined.
- `defaultTrainingDays(byDay: Map<string, Done[]>, now): Weekday[]`.
- `notifyCheck` (the kinds validator above) lives here and is used by `kinds.ts`.

`src/sync/push.ts` (new)
- `subscribe()`: must be called from a click handler; `Notification.requestPermission()` then
  `reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey })`, then
  `save_push_subscription`. On RPC failure it unsubscribes again (no orphan subscriptions).
- `unsubscribe()`: `delete_push_subscription`, then `sub.unsubscribe()` (both tried, either may fail offline).
- `checkSubscription()`: on app start and after each sync (throttled hourly): compares
  `getSubscription()` with `notify.endpoint` and the key id; re-saves, re-subscribes, or calls
  `touch_push_subscription`. Never prompts.
- `signOut()` (`runner.ts:182`) calls `unsubscribe()` first: a signed-out phone must not keep getting
  the last account's notifications. `deleteAccount()` likewise (the server
  deletes the rows anyway).
- `supabase.ts` gets the four RPC wrappers.

`src/sw.ts` (new; vite-plugin-pwa `strategies: 'injectManifest'`, `srcDir: 'src'`, `filename: 'sw.ts'`)
- `precacheAndRoute(self.__WB_MANIFEST)`, `cleanupOutdatedCaches()`, the same
  `globPatterns` as today (`vite.config.ts`, `workbox.globPatterns` moves to `injectManifest.globPatterns`).
- `message` handler for `{ type: 'SKIP_WAITING' }` → `self.skipWaiting()`, so `registerType:
  'prompt'` and the "a new version is available · reload" toast (`src/ui/updates.ts`) keep working.
- `push`: `event.waitUntil(show())`: parse JSON; `notificationFor(payload)`; if undefined still
  show a generic "workout guy" notification (never show nothing: Safari revokes silent pushers).
- `notificationclick`: close it; `clients.matchAll({ type: 'window', includeUncontrolled: true })`;
  focus one and `postMessage({ type: 'open', space, route })`, else
  `clients.openWindow('/' + route + (space ? '?space=' + space : ''))`.
- the page (`src/main.tsx`) listens for that message and reads `?space=` on load: switch space if
  needed (only to a space in the account's list), then set the hash, then drop the query string.
- `/sw.js` keeps its `Cache-Control: no-cache` header (`securityHeaders` in `vite.config.ts`);
  CSP needs no change: the browser talks to the push service, not the page, and
  `worker-src 'self'` already covers the worker.

## edge cases
- **offline training**: sets logged with no signal haven't synced by reminder time, so the server
  thinks nothing was logged and reminds. Mitigation: the reminder checks `updated_at` (client time
  of the set), so anything that syncs before the tick counts; the copy says "nothing logged yet",
  not "you skipped". Accepted (open question 2).
- **workout started, no set logged yet**: a workout in progress isn't a record until finished
  (`Workout` is written at the end), so 6:00 pm mid-warm-up can buzz. Rare; accepted.
- **two devices in different zones** (travelling with an iPad left home): each device is judged in
  its own `time_zone`; "logged today" uses that device's midnight. `training` is keyed per device,
  so each gets at most one a day.
- **DST**: local times come from Postgres `at time zone`; a 2:30 am reminder on a spring-forward
  day doesn't exist and is skipped (reminder times at 2–3 am are unlikely; documented, not fixed).
  The 5-minute window is in local wall time, so the fall-back hour can't send twice (keyed per date).
- **cron misses a tick** (Supabase hiccup): the window is 5 minutes, so a missed tick loses that
  day's reminder. Accept; a catch-up would send stale reminders.
- **quiet hours vs reminder time**: a training reminder set inside quiet hours is never sent; the
  card warns "this is inside your quiet hours" under the time picker.
- **trainer replies 10 times in a minute**: the 10-minute dedupe bucket and `Topic` collapse them.
  At most 20 pushes per user per day across types (a check in the sender; the rest are dropped
  and counted in the function log).
- **client leaves or is removed** between the trigger and the send: the sender re-checks
  membership of `payload.wg.space` before sending trainer events and drops them if gone.
- **program deleted before the push goes out**: the click lands on a missing program; the router
  falls back to today (as today for stale links).
- **same browser, two accounts**: the endpoint is unique; the second account's
  `save_push_subscription` takes it over, so the first account stops getting pushes there (sign-out
  already deletes it).
- **permission revoked in iOS Settings**: the push service returns 410 on the next send → row
  deleted; next open, `pushState` is `denied` and the card says so.
- **storage cleared by iOS, subscription kept**: `checkSubscription()` finds a subscription the app
  didn't know about, re-saves it after sign-in. Signed out after eviction: it unsubscribes it.
- **the space showing is a trainer's client space** (trainer looking at a client): pushes are
  about the account, not the space showing; a trainer's own client spaces never trigger their own
  pushes (trainer writes notify clients, not the trainer).
- **payload names**: a program or exercise name up to `LIMITS.name` fits under 2 KB; longer is cut
  to 60 chars with "…".
- **free-tier project paused**: a Supabase free project pauses after a week with no activity; a
  paused project sends nothing. With real users the app's syncs keep it awake.

## cost and free-tier limits
- Push services (Apple, Google FCM, Mozilla, Microsoft) charge nothing for web push.
- Supabase Free: 500,000 Edge Function invocations a month (Pro: 2 million, then $2 per million);
  `pg_cron` and `pg_net` add no charge beyond database resources. With the "call only when
  something is due" rule, invocations ≈ cron ticks that have work: at most 12 an hour → ~8,900 a
  month worst case, far under the quota whatever the user count, since one call sends up to 500.
- Function CPU: one push is an ECDH, an HKDF, an AES-GCM and an ES256 signature (cache the JWT per
  push-service origin for 12 hours): a few ms in WebCrypto; 500 per call fits the 2 s CPU limit.
- Database: one subscription row per device, outbox rows kept 7 days: negligible.
- Free projects pause after 7 days without use and have no backups; that's already true of sync.
- Cloudflare alternative (open question 1): Workers Free is 100,000 requests a day with 10 ms CPU
  per invocation, which a batch of pushes would exceed; it would need the paid Workers plan
  ($5/month) or one push per invocation.

## files to touch
- `src/domain/types.ts`: `Weekday`, `ClockTime`, `NotifySettings`, `AccountSettings.notify`.
- `src/domain/kinds.ts`: `notify` check in `accountSettings`.
- `src/domain/notify.ts` (+ test): state, quiet hours, due checks, payload validation, defaults.
- `src/sync/push.ts` (+ test with a fake `PushManager`): subscribe, unsubscribe, check.
- `src/sync/supabase.ts`: RPC wrappers; `src/sync/runner.ts`: sign-out/delete unsubscribe,
  hourly `checkSubscription` after sync.
- `src/sw.ts` (new) and `vite.config.ts`: `injectManifest`, the `SKIP_WAITING` message.
- `src/ui/updates.ts`: nothing if `registerSW` keeps working; check the reload path in e2e.
- `src/main.tsx`: the `open` message and `?space=` handling.
- `src/ui/router.ts`: `#/account/notify` (scroll to the card), like `backup`.
- `src/ui/components/Notifications.tsx` (new): the card and the offer card.
- `src/ui/screens/Sync.tsx`: the card under settings; `src/ui/screens/Today.tsx`: the offer.
- `supabase/schema.sql`: tables, RLS, functions, triggers, cron, `delete_account` lines.
- `supabase/functions/send-push/index.ts` (new) and a README line on secrets and `pg_cron` setup.
- `src/sync/schema.test.ts`: the PGlite tests below.
- `src/legal/privacy.html` and `PRIVACY_UPDATED` in `vite.config.ts`.
- `.env.example`: `VITE_VAPID_PUBLIC_KEY`.
- `e2e/notifications.spec.ts`.
- glossary terms: below (for `GLOSSARY.md` when this is built).

## tests
unit (vitest, `src/**/*.test.ts`):
- `notify.ts`: `pushState` for every combination (iOS tab → needs-install, iOS standalone
  default → off, denied, no PushManager); `inQuiet` with and without midnight wrap, edges
  (21:00 in, 08:00 out); `quietEnds` across a DST change in America/New_York and Europe/Berlin;
  `isDue` window edges; `notificationFor` rejects unknown types, cross-origin `navigate`, routes
  not starting `#/`, oversized strings; `defaultTrainingDays`.
- kinds: accepts a full `notify`; rejects `days: [7]`, duplicate days, `at: '18:10'`, `quiet`
  with `from === to`, non-boolean `program`.
- `push.ts`: subscribe saves and stores the endpoint; RPC failure unsubscribes; key change
  re-subscribes; signed-out with a subscription unsubscribes; `touch` false → re-save.

sync/SQL (PGlite, ADR 0001, `schema.test.ts`):
- `save_push_subscription`: rejects a non-push-service host, `http://`, a bad zone, long fields;
  the 11th device drops the oldest; another account taking an endpoint over; only the owner
  reads their rows; nobody reads `push_outbox`; `delete_account` removes both.
- triggers: a trainer's note reply queues one row per opted-in client; a client's own note doesn't;
  an edit within 10 minutes dedupes; a deleted reply doesn't queue; a personal space never queues;
  a draft program doesn't queue until `finishDraft`'s update; a template doesn't.
- `queue_due_pushes(p_now)`: training due at 18:00 Chicago with nothing logged → queued; a set
  pushed that morning → not; a weekday not chosen → not; no active program → not; twice in the
  same window → one row; check-in with this week's check-in → not, without → one row for the user;
  backup after 31 days unseen → one; same fixed cases as `isDue`.

edge function: its pure parts (`notify.ts`, payload building, response → action mapping) are
unit-tested in `src/domain`; the encryption is checked against RFC 8291's test vector
(appendix A) in a vitest test of the shared crypto module.

e2e (playwright, 390×844, Chromium):
- `notifications.spec.ts`: signed in (test server fixture), `context.grantPermissions(['notifications'])`
  and an init script stubbing `pushManager.subscribe` → the card shows "turn on for this phone";
  tap → `save_push_subscription` called with the stub's keys; types saved to settings and still
  there after a reload; "turn off" deletes it; with permission denied the card shows the settings
  hint; with `display-mode` not standalone and an iPhone user agent it shows the home-screen hint;
  the offer card appears after the first finished workout and "no thanks" hides it for good.
- service worker: dispatch a push to the registered worker via CDP
  (`ServiceWorker.deliverPushMessage`) with a note-reply payload → a notification is shown
  (`registration.getNotifications()`); simulate the click path by posting `{ type: 'open', … }`
  and checking the route and space switch. Plus: after a new build, the "reload" toast still works.
- manual (once per release that touches this): a real iPhone home-screen app gets each type, with
  the app closed, and a tap opens the right place; a Safari tab shows the hint.

## privacy & security
privacy policy (`src/legal/privacy.html`):
- "What we store": add **Notifications, if you turn them on:** for each phone or browser you turn
  them on for, the address its push service gives us to reach it, the encryption keys that go
  with it, its time zone, a short name like "iPhone · home screen", and when it last synced; and
  which notifications you chose, your reminder days and times, and your quiet hours (with your
  settings). A subscription address identifies the device to its push service, so it's personal data.
- "Service providers": add **Apple, Google, Mozilla or Microsoft** (whichever makes your
  browser): delivers notifications to your device. Notification contents are encrypted so they
  can't read them; they see that a notification was sent to your device, and when.
- "Who can see it": nobody but you sees your subscriptions or settings; your trainer can't see
  whether you have notifications on.
- "Keeping and deleting": turning notifications off on a phone, signing out, or deleting the
  account deletes that phone's (or every) subscription; queued notifications are deleted after 7 days.
- bump `PRIVACY_UPDATED`.

threats:
- **server-side request forgery**: the sender POSTs to stored endpoints; `save_push_subscription`
  allows only `https://` URLs on the known push-service hosts, checked again in the sender.
- **spam via trainer actions**: a trainer can make a client's phone buzz by replying; capped by the
  dedupe bucket, `Topic` and the 20-a-day cap, and only for clients who opted in.
- **content leak**: payloads are end-to-end encrypted to the device (RFC 8291); they carry only a
  program or exercise name, ids and a route. The lock screen shows them: a client who doesn't want
  "bench press" on their lock screen turns that type off (or iOS's "show previews: when unlocked").
- **worker trust**: the worker validates the payload and only opens same-origin `#/` routes; the
  page only switches to a space in the account's own list.
- **secrets**: VAPID private key and cron secret only in Supabase function secrets; the function
  rejects calls without the secret header; the service-role key never leaves Supabase.
- the outbox is not readable through PostgREST (no grants); subscriptions are readable by their
  owner only.

## glossary (proposed terms, for GLOSSARY.md)
- **push subscription**: one phone or browser's permission and address for notifications;
  per device, never synced or backed up.
- **notification types**: training reminder, new program, note reply, check-in due, backup
  reminder; each off until chosen, chosen per account.
- **training reminder**: a notification on chosen weekdays at a chosen time if nothing was logged
  that local day. Not tied to a program day (programs have no dates).
- **quiet hours**: a daily window, in each device's time zone, when nothing is sent.

## open questions
1. **Who sends: Supabase (pg_cron + Edge Function) or a Cloudflare Worker on a cron?**
   **Recommend Supabase**: the decisions need the data (settings, logs, memberships), so a Worker
   would need the service-role key outside Supabase and a round trip per check; free-tier CPU
   limits fit Supabase better (above); one deploy target for server logic. Cloudflare stays the
   host for the app. This is the first server process the project runs: worth it only if the
   owner wants reminders enough to keep a function deployed and VAPID keys safe.
2. **"Planned day not started by a set time" without dates**: recommend **weekday + time per
   account** (above) over adding a schedule to programs (which would touch the program editor,
   copying, assigning and the client merge in `push_records`). If trainers later want to set a
   client's training days, that's a program field and a bigger phase.
3. **Names in the payload** (program, exercise): recommend **yes**, they make the notification
   useful and are encrypted in transit; the alternative "your trainer replied to a note" is safer
   on a lock screen. Could be a "hide details" setting later.
4. **Backup reminder**: phase 24's nudge counts a sync as data leaving the phone, so a signed-in,
   syncing phone never needs it; the push only reaches phones that stopped syncing, which probably
   also stopped opening the app. **Recommend shipping it last, or dropping it**: small value,
   and it's the one type that reaches people who've gone quiet.
5. **Notifications for trainers** (a client finished, wrote a note, checked in): out of scope
   here; recommend a follow-up once client-side volume is known, with a daily digest rather than
   one per event.
6. **App icon badge** (count of unread replies): recommend **not now**; it needs a definition of
   "unread" the app doesn't have.
7. **Check-in tap opens the sheet straight away?** Recommend yes (`#/today?checkin`), one tap fewer.
8. **Push encryption code: ours or a dependency?** Recommend a small WebCrypto module of our own
   (~150 lines, RFC test vectors in CI) over an npm package with Node-only crypto; revisit if a
   maintained Deno/Workers-native library is clearly better.
9. **Quiet hours per device or per account?** Recommend **per account, judged in each device's
   zone** (simple, and travelling works); per device is a settings screen nobody wants.

## suggested slices
1. **plumbing**: VAPID keys and env, `push_subscriptions` + RPCs + RLS + PGlite tests, `sw.ts`
   with `injectManifest` (update toast still works), `push.ts`, the account card with on/off and
   "send a test" (queue + Edge Function + cron drain), privacy policy. Ships a working test push.
2. **trainer events**: `notify.program` / `noteReply`, the records triggers, space switching on
   tap, dedupe, the daily cap, e2e for the click path.
3. **reminders**: `notify.training` / `checkIn` / `quiet`, `queue_due_pushes`, the index, weekday
   chips and time pickers, default days, the offer card.
4. **backup reminder** (if kept, open question 4) and `GLOSSARY.md` terms.

Sources consulted for the iOS and pricing facts: WebKit, "Web Push for Web Apps on iOS and
iPadOS" (https://webkit.org/blog/13878/) and "Meet Declarative Web Push"
(https://webkit.org/blog/16535/); Maximiliano Firtman's iOS PWA notes (https://firt.dev/notes/pwa-ios/);
Supabase Edge Function pricing (https://supabase.com/docs/guides/functions/pricing).
