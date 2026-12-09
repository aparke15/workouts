# phase 36: lock-screen rest timer

## goal
Let rest keep working when the phone is locked or in a pocket, the way Hevy and Strong show it as a
Live Activity. The lifter logs a set, locks the phone, and still hears or feels the rest end and can
see the time left on the lock screen, without opening the app. Today the rest is a countdown inside
the page (`src/ui/restTimer.tsx`): once iOS suspends a locked home-screen app, nothing runs, so the
end beep comes late (when the phone is unlocked) or never comes.

A native Live Activity needs an App Store app, and the plan rules that out ("installable PWA … no
app store", `workouts-plan.md:10`; "native apps" under non-goals, `workouts-plan.md:236`). This
spec gets as close as a home-screen web app can in late 2026, and puts the native wrapper to the
owner as an open question (1).

## what the platform allows (December 2026)
What each option does on an installed home-screen app. Facts that need checking on a real phone
before building are marked **verify**.

| option | iOS home-screen app | Android (Chrome, installed) | verdict |
|---|---|---|---|
| JS timers (`setInterval`/`setTimeout`) | the page is suspended a few seconds after locking or switching apps; timers stop. If iOS needs the memory it may kill the page; the in-memory `state` in `restTimer.tsx` is then lost | throttled once hidden (about once a minute after 5 min); the page may be frozen later | not enough on its own. The rest is already worked out from `endAt` (wall clock), so it shows the right time on return |
| Web Audio (`AudioContext`, today's `beep`/`tone`) | stops when the page is suspended. It also follows the ring/silent switch, so on a muted iPhone today's end beep is silent | keeps going a while, then is frozen with the page | only good while the app is on screen |
| `<audio>` element playing a track + **Media Session API** | a playing media element keeps sounding when locked, and the lock screen and Control Center show "now playing" with title, artist, artwork, a progress bar with time elapsed and left (`setPositionState`), and buttons for the action handlers that are set. It ignores the silent switch. Costs: it **interrupts the user's music** (it takes the media session), and home-screen apps have had audio-session bugs across iOS releases (**verify** on each iOS 26.x) | the same: media notification on the lock screen and in the shade with position and buttons; takes audio focus from the music app (media over ~5 s) | **the only offline way to get a lock-screen countdown and an on-time sound.** Recommended as an opt-in mode |
| Notification Triggers (`showTrigger: new TimestampTrigger(t)`) | not supported | only behind a Chrome flag since an origin trial in 2019–2020; never shipped | don't plan on it |
| Periodic Background Sync / Background Sync | not supported | periodic sync runs at most about every 12 h | no use for a 90-second rest |
| **Web Push** from a server at rest end | supported for home-screen apps since iOS 16.4; Declarative Web Push since iOS 18.4 (the system shows the notification itself, no service-worker run needed). Shows on the lock screen and is mirrored to a paired Apple Watch, with sound and haptics; doesn't stop music. Needs a network connection at the gym, sign-in, notification permission from a tap, and a server that sends at the right second; APNs may delay, batch or drop messages (urgency `high` is a hint). No countdown is shown, only the "rest over" alert | the same through FCM; no countdown | a good second mode for people who listen to music; needs phase 35's push setup and a scheduler on the server |
| Screen Wake Lock (`navigator.wakeLock`, already used by `useWakeLock` in `IntervalRunner.tsx`) | works in home-screen apps from iOS 18.4. Released when the page is hidden or the user locks the phone | works | keeps the phone from locking itself while it is out on the bench; does nothing once it is locked or in a pocket. Cheap, offered as a setting |
| `navigator.vibrate` | not supported (today's `beep()` vibration does nothing on iPhone) | works while the page runs | Android only |
| Live Activities / Dynamic Island | native ActivityKit only; no web API, and none announced | n/a (Android "live updates" are native too) | needs a native wrapper, open question 1 |

What iOS does to the page today, in order: the lifter logs a set → `startRest` sets the module
`state` → they lock the phone → within seconds the page is suspended; the 250 ms interval in
`RestTimerBar` stops → rest ends unseen → on unlock the interval runs again, `left ≤ 0` and
`!fired`, so `beep()` plays then (late) and `stopRest` clears the bar 4 s later, so the lifter
coming back 40 s late sees the bar vanish instead of how long ago rest ended. If iOS killed the page
in the meantime, the app reopens with no rest at all.

## recommended approach
Three layers, each useful alone, shipped in this order (see suggested slices):

1. **a rest that survives the page** (everyone, no setting): persist the rest in local settings,
   restore it on relaunch, show "rest over · +0:40" counting up instead of vanishing, and don't
   play a stale beep when coming back long after the end.
2. **rest on the lock screen** (opt-in per phone, works offline): each rest plays a generated
   **rest track**: an audio file exactly as long as the rest, near-silent, with the end cue baked
   in at its end. The media pipeline, not JavaScript, plays the cue at the right moment, so it is on
   time even while the page is suspended. Media Session shows the countdown and ±15 / skip buttons on
   the lock screen. Trade-off said plainly in the setting: it pauses the lifter's music.
3. **a notification when rest ends** (opt-in per phone, signed in, online; after phase 35): the
   phone tells the server "rest ends at T"; the server sends a web push at T. Keeps the music
   playing; no countdown on the lock screen.

Plus a **keep screen on during a workout** setting reusing the interval runner's wake lock.

Why the track instead of a silent loop plus a JS-timed beep (the usual web trick): a silent loop
keeps the media session alive, but the beep still needs JS to run at the end, which iOS doesn't
promise for a suspended page. With the cue inside the track, the only thing that must keep running
is audio playback, which is exactly what iOS keeps running.

## scope
in:
- persisted rest (`rest.current` in local settings), restored on launch; overtime display; no late
  beep after a grace period.
- per-phone setting "when the phone is locked": nothing · show rest on the lock screen · notify me
  when rest ends (the last only when signed in and phase 35's push is set up).
- the rest track: a WAV built on the phone per rest, played from a `blob:` URL by one hidden
  `<audio>` element; Media Session metadata, position, and action handlers.
- ±15 s, skip, and workout pause/resume keep the track in step.
- the rest-end push: a server row per pending alarm, a scheduler that sends it, cancel on
  skip/adjust/stop; the push itself reuses phase 35's subscription and sending.
- per-phone setting "keep the screen on during a workout" (wake lock while a workout session runs).
- CSP: `media-src 'self' blob:` so the track can play.

out (non-goals):
- a native app, Live Activities, Dynamic Island, Apple Watch app (open question 1).
- lock-screen countdowns for timed sets in the logger and for the interval runner. They use the
  same `beep`/`tone` and would benefit from the same track; a later phase can reuse `restTrack.ts`
  (open question 5).
- mixing the rest cue into the user's music without interrupting it: not possible from the web on
  iOS (the "ambient" audio session doesn't play while locked).
- a rest-only pause button (rest pauses with the workout, as today).
- changing how long rests are or when they start (`afterSet` is unchanged).

## user stories
- as a lifter with no music, I turn on "show rest on the lock screen" once; after each set I lock
  the phone, glance at the lock screen to see "rest · squat 1:12 left", and hear three beeps when
  it ends, even with the silent switch on.
- as a lifter with my own music, I pick "notify me when rest ends"; my music keeps playing and my
  phone (and watch) buzz with "rest over" when it's time.
- as a lifter, I tap the "+15" skip button on the lock screen to rest longer without unlocking.
- as a lifter, I unlock the phone a minute after rest ended and see "rest over · +1:02", not a bar
  that blinks away, and no beep out of nowhere.
- as a lifter, the app got closed while I was on the phone between sets; reopening it shows the
  rest still counting.
- as a lifter with the phone propped on the bench, I turn on "keep the screen on" so it doesn't go
  dark mid-rest.

## ux
All at 390px, thumb zone, no hover, theme tokens only, as in earlier phases.

**rest bar** (`RestTimerBar`, `src/ui/restTimer.tsx`)
- Unchanged while counting down.
- At the end, on time (the page saw `left` reach 0 within `LATE_MS` = 5 s of `endAt`): beep (or,
  in track mode, the track already did), "rest over · go", then **overtime**: the big number counts
  up, "+0:04", on `bg-hit`. It no longer auto-dismisses after 4 s; it stays until "ok", the next
  set is logged (`afterSet` starts or stops a rest as today) or `OVERTIME_MAX` = 10 min passes.
- At the end, late (the page was suspended and wakes after `endAt + LATE_MS`): no beep, no
  vibration; the bar shows "rest over · +1:02" straight away. The label stays (`rest over ·
  squat`) so it's clear which rest it was.
- `role="timer"` and `aria-label="rest timer"` stay; overtime text is "rest over, 1 minute 2
  seconds ago" for screen readers (not announced live).
- Under the bar, only the first time a rest starts on a phone where the setting is "nothing" and
  the app runs from the home screen: a one-line hint "rest stops when the phone locks · settings ›"
  with an ✕; dismissed for good (`rest.hintSeen`). Never shown in a browser tab.

**settings** (the account screen's settings section, next to the get-ready countdown; device-local,
so labelled "on this phone")
- "when the phone is locked" — a `Segmented` (or radio list at 390px if three labels don't fit):
  - **nothing** (default): help "rest keeps time, but you'll only hear the end with the app open."
  - **lock screen**: help "shows the rest on the lock screen and beeps when it ends. Pauses your
    music while you rest." Choosing it plays a 1 s test cue from the tap (unlocks audio) and shows
    "you should have heard a beep · didn't?" linking to a short troubleshooting note (silent
    mode doesn't matter; check volume; home-screen app on iOS 26+).
  - **notify me**: help "sends a notification when rest ends. Keeps your music playing. Needs
    internet." Shown only when signed in and phase 35's push is available in this build; choosing
    it runs phase 35's permission flow (from the tap); refused → falls back to "nothing" with the
    message phase 35 uses.
- "keep the screen on during a workout" — a checkbox, help "uses more battery."
- In a browser tab (not installed), the section adds "works best from the home screen" (same
  check as `src/ui/updates.ts` / the install prompt uses for standalone mode).

**lock screen / Control Center / Android media notification** (track mode)
- title: `rest · squat` (the `Rest.label`, so a superset reads `rest · squat + press`).
- artist: `next: squat · set 3 of 4` when `afterSet` says where to go next; otherwise the program
  day name. album: `workout guy`.
- artwork: `icon-512.png` (and `icon-192.png`).
- position: duration = the rest's `total`, position = seconds rested; the system bar shows "1:12"
  and "−0:48".
- buttons: `seekbackward` → +15 s rest ("back" gives more time left); `seekforward` → −15 s;
  `pause` → skip rest (ends the track, so the lifter's music app can take over again);
  `nexttrack` → skip rest; `play` → resume only if the workout was paused from the app. `seekto`
  is not handled (dragging the bar does nothing). `seekOffset` 15. iOS draws skip-15 buttons when
  seek handlers are set (**verify** the shown number matches; if iOS draws 10, use 10 and label the
  in-app buttons the same).
- after the cue: the track ends, `playbackState = 'none'`, metadata cleared; "now playing"
  disappears after the system's delay.

**today / logger**: no changes, except that `Today.tsx` shows the "workout" bar with a "screen on"
dot when the wake lock is held (small, `text-dim`), so the battery cost is visible.

## data model
No new record kind, no synced fields, no Dexie version bump. Everything is device-local in the
`settings` table (`getSetting`/`setSetting`, `src/db/db.ts:101`), like the workout stopwatch
(`SESSION_KEY = 'workout.current'`, `src/db/workout.ts:31`), because it is about this phone.

local settings keys:
```ts
// src/ui/restTimer.tsx (or src/db/rest.ts)
export const REST_KEY = 'rest.current';      // JSON of PersistedRest, deleted when rest stops
export const LOCK_MODE_KEY = 'rest.lockMode'; // 'off' | 'track' | 'push'; missing = 'off'
export const KEEP_AWAKE_KEY = 'workout.keepAwake'; // '1' or missing
export const REST_HINT_KEY = 'rest.hintSeen';  // '1' or missing

interface PersistedRest {
  endAt: number;        // ms, wall clock
  total: number;        // seconds
  label: string;
  next?: string;        // "squat · set 3 of 4", for the lock screen
  pausedLeft?: number;  // ms, while the workout is paused
  alarmId?: string;     // push mode: the server row to cancel
}
```
- `RestState.fired` stays in memory only; on restore it is `true` when `Date.now() > endAt +
  LATE_MS` (so a relaunch never beeps).
- Restore: on app start, after `currentSession()` resolves, `restoreRest()` reads `REST_KEY`; it is
  kept only if a workout session exists and `Date.now() < endAt + OVERTIME_MAX`; otherwise deleted.
  `stopRest` (and `finishWorkout`/`discardWorkout`, which already call it from `Today.tsx:432,462`)
  delete it; leaving the space (`sync/spaceLifecycle.ts`) clears it with the session.
- Writes are fire-and-forget after the in-memory update (`emit()` first), so the bar never waits on
  IndexedDB; a failed write only loses relaunch survival.

server (push mode only, `supabase/schema.sql`):
```sql
create table if not exists rest_alarms (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade default auth.uid(),
  subscription_id uuid not null,  -- phase 35's push subscription row for this phone
  fire_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists rest_alarms_fire_at on rest_alarms (fire_at);
```
- RLS: a user inserts/deletes only their own rows (`user_id = auth.uid()`), and only for a
  `subscription_id` they own; no select or update from clients.
- RPCs: `set_rest_alarm(p_subscription uuid, p_fire_at timestamptz) returns uuid` (replaces any
  pending row for that subscription, so one phone has at most one alarm; rejects `fire_at` more
  than 3600 s + 60 s ahead or in the past) and `cancel_rest_alarm(p_id uuid)`.
- sender: a `pg_cron` job every second (sub-minute schedules, pg_cron ≥ 1.5 as on Supabase) selects
  rows with `fire_at <= now()`, deletes them (`delete … returning`, so each fires once even if a run
  overlaps), and calls phase 35's send function (edge function via `pg_net`) with a fixed payload.
  Rows older than 2 min when picked up are dropped unsent (the lifter is long past the rest).
- payload (Declarative Web Push on iOS, regular push elsewhere): title "rest over", body "time for
  your next set", `tag: 'rest'` (replaces an earlier one), `navigate` to `/`, urgency `high`, TTL
  30 s. **No exercise name or label** goes to the server, Apple or Google (privacy).
- account deletion: `on delete cascade` from `auth.users`; also deleted with the subscription when
  phase 35 removes one.

## domain logic
`src/domain/restClock.ts` (new, pure)
```ts
export const LATE_MS = 5_000;
export const OVERTIME_MAX = 10 * 60_000;
export type RestView =
  | { kind: 'counting'; left: number; pct: number }        // seconds left, whole, ceil
  | { kind: 'paused'; left: number; pct: number }
  | { kind: 'over'; over: number; late: boolean }          // seconds since endAt
  | { kind: 'gone' };                                      // past OVERTIME_MAX
export function restView(r: { endAt: number; total: number; pausedLeft?: number }, now: number, firedOnTime: boolean): RestView;
export function shouldBeep(r: { endAt: number; fired: boolean; pausedLeft?: number }, now: number): boolean; // now ≥ endAt && now < endAt + LATE_MS && !fired && not paused
```
`RestTimerBar` renders from `restView`; the beep effect uses `shouldBeep`. In track mode the
in-page beep is skipped while the track is playing (`restTrack.playing`), so the cue is never heard
twice; if the track failed to start (`play()` rejected) the in-page beep still runs.

`src/domain/restTrack.ts` (new, pure; builds bytes, no DOM)
```ts
export const TRACK_RATE = 4000;   // Hz; the cue is 880 Hz, well under Nyquist
export function restTrackWav(seconds: number, cue?: { freq: number; beeps: number }): Uint8Array;
```
- 8-bit unsigned mono PCM WAV: a 44-byte RIFF header, then `seconds × TRACK_RATE` samples of
  near-silence (128 ± 1 dither, so no player treats it as empty; **verify** that pure 128 also
  works and drop the dither if so), then the cue: three 200 ms 880 Hz beeps 300 ms apart (the
  same pattern as `beep()`), then 300 ms of silence.
- size: 4 KB a second: 90 s ≈ 360 KB, 5 min ≈ 1.2 MB, the 3600 s maximum (`restSeconds` is
  `int(…, 0, 3600)` in `src/domain/kinds.ts:120`) ≈ 14.4 MB. Built in one pass into a
  `Uint8Array`; the old blob URL is revoked whenever a new track replaces it.
- `seconds` is the time **left**, not the total: the track always ends with the cue at `endAt`.

`src/ui/restTrack.ts` (new; owns the one hidden `<audio>` element and Media Session)
- `playTrack(rest)`: build `restTrackWav(ceil(left))`, set `audio.src = URL.createObjectURL(blob)`,
  `audio.play()` (must be inside a tap: it runs from the same handlers that call `unlockAudio()`
  today: `Logger.tsx:235` on ✓, `:352`, `:397`; `startRest` is called synchronously from there via
  `afterSet` at `Logger.tsx:240–242`). Then `mediaSession.metadata`, handlers, `setPositionState(
  { duration: total, position: total − left, playbackRate: 1 })`, `playbackState = 'playing'`.
- `adjustRest(±15)`: rebuild for the new time left, swap `src`, play, update position (seek
  handlers call the same `adjustRest` as the in-app buttons, so `RestTimerBar` and the lock screen
  agree).
- `pauseRest`/`resumeRest` (from `WorkoutBar.tsx:43–46`): `audio.pause()` / rebuild and play;
  `playbackState` follows.
- `stopRest`: `audio.pause()`, remove `src`, revoke the URL, clear metadata and handlers,
  `playbackState = 'none'`.
- `ended` event: mark `fired`, show overtime; no in-page beep (the track had it).
- interruptions (a call, Siri, the user starts their music): the element fires `pause` without us
  asking. The rest keeps going by the clock in the app; the lock screen shows the other app. The
  next time the page runs (`visibilitychange` to visible), if the rest is still counting, nothing
  is restarted automatically (that would stop the music again); the bar shows a small "▶ lock
  screen" button to put the track back. The end cue then comes only from the in-page beep (late if
  suspended). Documented in the setting's troubleshooting note: "music wins".
- `play()` rejected (no gesture, `NotAllowedError`): fall back to today's behaviour for that rest
  and log a dev-only warning; the setting stays on.
- Feature detection: `'mediaSession' in navigator` gates the metadata; the track itself works
  without it (sound only).

`src/ui/restAlarm.ts` (new; push mode)
- On `startRest`/`adjustRest`/`resumeRest`: `set_rest_alarm(subscription, endAt)`; on
  `stopRest`/`pauseRest`: `cancel_rest_alarm(alarmId)`. Fire-and-forget through the sync layer's
  Supabase client; offline → the call fails quietly and the in-page behaviour is all there is (the
  bar shows a small "no signal · no notification" note for that rest).
- Calls are debounced 500 ms so a burst of ±15 taps sends one RPC.
- Logging the next set before the alarm fires replaces or cancels it (one alarm per phone).
- The app's own notification is suppressed when the app is in front: phase 35's service worker
  push handler (Android, and iOS without Declarative Web Push) skips showing `tag: 'rest'` when a
  visible client exists; with Declarative Web Push the system shows it anyway, which is acceptable
  (the in-app bar beeps at the same time; open question 4).

`src/ui/components/useWakeLock.ts` (moved out of `IntervalRunner.tsx`, unchanged)
- `IntervalRunner` imports it from here; `App.tsx` (or `Today.tsx`'s workout shell) calls
  `useWakeLock(keepAwake && session !== null && !session.pausedAt)`.

## edge cases
- **superset**: one rest per round (`afterSet`); the track's title is the superset label.
- **"stop"/no rest** (`rest === 'stop'` at `Logger.tsx:241`): stops the track and cancels the
  alarm, as it stops the bar today.
- **edit of a logged set** (`rest: 'keep'`): track and alarm untouched.
- **rest under 5 s**: no track or alarm (not worth interrupting music); the bar runs as today.
- **two rests back to back** (skip then log): the old track is stopped and its URL revoked before
  the new one plays; one `<audio>` element only.
- **workout paused** while resting: track paused, alarm cancelled; resume rebuilds both.
- **workout finished or discarded mid-rest**: `stopRest` (already chained at `Today.tsx:432,462`).
- **space switched mid-rest**: the session is hidden (not ended), so the rest keeps going; leaving
  the space clears both.
- **app killed by iOS** during rest: track mode — playback stops with the page (iOS doesn't kill a
  page that is playing, but may under memory pressure); on relaunch the rest is restored without
  sound. Push mode — the server alarm still fires.
- **clock changes** (time zone travel, manual clock change): rest uses `Date.now()` as today; a
  jump makes the bar and the track disagree until the next adjust. Accepted.
- **device on silent / Do Not Disturb / Focus**: track mode ignores the silent switch (media);
  push follows Focus settings (the lifter may need to allow the app).
- **AirPods / Bluetooth**: the cue plays in the headphones; the lifter's music is paused (track
  mode). Taking the AirPods out pauses the track (system behaviour) → handled as an interruption.
- **volume at 0**: no cue. The test cue in settings is the safeguard.
- **two phones in one account, both in push mode**: alarms are per subscription, so only the phone
  that logged the set is notified.
- **browser tab, not installed**: track mode works in Safari and Chrome tabs too (Media Session is
  not home-screen-only); push needs the home-screen app on iOS.
- **low-end Android**: building a 14 MB buffer for an hour's rest may pause the UI ~100 ms;
  accepted (rare; most rests ≤ 5 min).
- **old app version**: no synced data changes, so mixed versions don't matter.

## files to touch
- `src/domain/restClock.ts` (+ test): `restView`, `shouldBeep`, constants.
- `src/domain/restTrack.ts` (+ test): `restTrackWav`.
- `src/ui/restTimer.tsx`: persist/restore, overtime, late handling, call into `restTrack`/`restAlarm`
  by mode; `startRest` gains an optional `next` string for the lock screen.
- `src/ui/restTrack.ts` (new): audio element, Media Session.
- `src/ui/restAlarm.ts` (new): alarm RPCs.
- `src/ui/components/useWakeLock.ts` (new, moved from `IntervalRunner.tsx`); `IntervalRunner.tsx`
  imports it.
- `src/ui/screens/Logger.tsx:240–242`: pass where `next` goes (from `afterSet`'s `next` and the set
  number) into `startRest`.
- `src/App.tsx`: `restoreRest()` on start; wake lock for a running workout.
- the settings screen (where `countdown` is set, also reachable from `Timers.tsx`): "when the phone
  is locked", "keep the screen on", test cue.
- `src/ui/components/WorkoutBar.tsx`: "screen on" dot.
- `vite.config.ts` `securityHeaders`: add `"media-src 'self' blob:"` (today `media-src` falls back
  to `default-src 'self'`, which would block the `blob:` track).
- `supabase/schema.sql`: `rest_alarms`, RLS, `set_rest_alarm`, `cancel_rest_alarm`, the `pg_cron`
  job (slice 3, after phase 35's tables exist).
- `src/legal/privacy.html`: settings line, and the push-mode paragraph.
- `e2e/rest-lock.spec.ts`; `GLOSSARY.md`: terms below.

## tests
unit (vitest):
- restClock: counting/paused/over/gone at the boundaries (`endAt − 1`, `endAt`, `endAt + LATE_MS
  − 1`, `+ LATE_MS`, `+ OVERTIME_MAX`); `shouldBeep` false when late, paused or fired; ceil of
  partial seconds matches today's `Math.ceil` in `RestTimerBar`.
- restTrack: header fields (RIFF/WAVE, rate 4000, 8-bit, mono, data length) for 0, 1, 90 and 3600
  s; total length = header + (s × 4000) + cue; samples before the cue within 128 ± 1; the cue starts
  at exactly `s × 4000` and has three bursts of 800 samples; non-integer seconds rounded up.
- persistence (fake-indexeddb, like other db tests): `startRest` writes `rest.current`, `stopRest`
  deletes it, restore keeps a rest with a session and drops one without, drops one past
  `OVERTIME_MAX`, marks a late one as fired.
- sync (PGlite, ADR 0001): `set_rest_alarm` keeps one row per subscription, rejects someone
  else's subscription and far-future/past times; `cancel_rest_alarm` only deletes own rows; the
  sender query deletes and returns due rows once and drops rows older than 2 min.

e2e (playwright, 390×844, Chromium; `page.clock` as in `timers.spec.ts`):
- `rest-lock.spec.ts`:
  1. default mode: log a set with 90 s rest, `page.clock` +95 s → bar shows "rest over · +0:05"
     and stays; "ok" dismisses. Reload mid-rest → the bar comes back with the right time left.
     Simulate a late return (hide the page with `visibilitychange`, run the clock +60 s past the
     end, show) → overtime shown, no beep (spy on `AudioContext` oscillator `start`).
  2. lock-screen mode (launch with `--autoplay-policy=no-user-gesture-required`): log a set →
     `navigator.mediaSession.metadata.title` is "rest · …", an `<audio>` element has a `blob:`
     src and is playing; invoke the `seekbackward` handler (exposed for tests through the
     element's handlers map in a test build, or by `mediaSession.setActionHandler` spy) → bar
     shows 15 s more; skip → metadata cleared and src removed. Pausing the workout pauses the
     element.
  3. CSP: the built preview serves `media-src 'self' blob:` (the track plays with no CSP error in
     the console).
- Push mode is covered by the PGlite tests plus phase 35's push tests; no e2e (no push service in
  CI).

manual, on real phones before release (record results in the PR):
- iPhone, iOS 26.x home-screen app: track mode with the phone locked for 60/90/180 s rests, with
  the silent switch on, with AirPods, with music playing first (music stops; does it resume after
  the cue?), after a phone call mid-rest; lock-screen buttons ±15 and skip; the cue on time within
  ~1 s.
- iPhone, push mode: latency from `fire_at` to the notification on LTE and gym Wi-Fi, over 20
  rests; on an Apple Watch.
- Android Chrome installed app: track mode, media notification, lock-screen buttons; push mode.

## privacy & security
- privacy policy (`src/legal/privacy.html`):
  - "your settings" line: add "whether rest shows on your lock screen or sends a notification, and
    whether the screen stays on during a workout (kept on this phone only)".
  - push mode, new item: "**Rest alarms, if you turn on rest notifications:** when your rest ends
    and which of your devices to notify, kept only until the notification is sent (at most an
    hour), so our server can send it. It doesn't include what exercise you're doing." The push
    itself goes through Apple's or Google's push service, as phase 35 describes.
  - track mode stores nothing and sends nothing: the audio is built and played on the phone.
- the lock screen shows the exercise name (title) and next set while resting, readable by anyone
  holding the locked phone. The setting's help says so; open question 3 asks whether to hide it.
- threats: `set_rest_alarm` is bounded (one row per subscription, ≤ 1 h ahead) so a client can't
  use it to queue a flood of pushes; it checks subscription ownership; the payload is fixed on the
  server (a client can't make the server push arbitrary text); rows are deleted on send. The
  `blob:` addition to `media-src` only allows media the page itself created.

## open questions
1. **Native wrapper (Capacitor) for a real Live Activity?** A thin Capacitor shell around the same
   web build would give: an ActivityKit Live Activity and Dynamic Island countdown (needs a small
   Swift widget extension), exact local notifications at rest end
   (`UNTimeIntervalNotificationTrigger`, offline, doesn't stop music), and on Android a foreground
   notification with a chronometer. Costs: an Apple Developer account ($99/year), a Mac with Xcode
   for every release, App Store review or TestFlight (builds expire after 90 days), a second
   update channel beside the PWA's "reload" prompt (`registerType: 'prompt'`), and it reverses the
   "no app store / no native apps" decision. It would also unlock the "possible in the future"
   items that need it (Apple Health, Watch). **Recommend not now**: ship the PWA layers, use them
   for a few weeks, and revisit only if track mode's music interruption and push mode's network
   dependence both turn out to be deal-breakers for the main user.
2. **Which mode first, and which default?** The main user is on an iPhone; does she lift with
   music? If yes, track mode stops her music every rest, and push mode (slice 3, needs phase 35
   and signal at the gym) is the one she'd use. **Recommend shipping slices 1–2 first** (offline,
   no server) with "nothing" as the default, and slice 3 right after phase 35.
3. **Exercise name on the lock screen?** Track mode shows "rest · squat" to anyone who sees the
   phone. **Recommend showing it** (that's the point, and it's a lift name, not health data), with
   a note in the setting's help.
4. **Push mode while the app is open**: with Declarative Web Push, iOS shows the notification even
   if the app is in front, so the lifter gets the in-app beep and a banner. **Recommend accepting
   it** over cancelling the alarm on every `visibilitychange` (which would make a locked phone miss
   it when the page didn't get to run its hide handler).
5. **Reuse the track for timed sets and the interval runner?** Same problem (they go quiet when
   locked), same fix (a track with cues at each phase change, built from `timeline()` in
   `src/domain/intervals.ts`). **Recommend a later phase**, once track mode has proven itself on
   the owner's phone.
6. **Overtime cap**: 10 minutes, then the bar clears. Strong/Hevy keep counting until the next
   set. **Recommend 10 min** so a forgotten rest doesn't sit on screen for the rest of the day.

## glossary (proposed, for `GLOSSARY.md`; not added by this spec)
- **Overtime**: how long ago a rest ended, shown counting up until the next set is logged or the
  rest is dismissed. _Avoid_: extra rest.
- **Rest track**: the audio file a phone builds for one rest in lock-screen mode: as long as the
  time left, silent, with the end beeps at its end, so the beeps come on time while the phone is
  locked. _Avoid_: silent audio hack, keep-alive.
- **Rest alarm**: the server's note to send one phone a "rest over" push at a given time (push
  mode). One per phone at most; deleted once sent. _Avoid_: reminder (phase 35's reminders are
  about workouts, not rests).

## suggested slices
1. **rest that survives the page**: `restClock.ts`, persisted `rest.current` and restore,
   overtime, no late beep, `useWakeLock` extracted and the "keep the screen on" setting, the
   one-time hint; e2e part 1. No new permissions, no server.
2. **lock-screen rest (track mode)**: `restTrack.ts` (domain + ui), Media Session handlers, the
   setting with test cue, `media-src` CSP, `startRest`'s `next` line, privacy settings line; e2e
   parts 2–3; the manual iPhone/Android checklist.
3. **rest notifications (push mode)**, after phase 35: `rest_alarms`, RPCs, `pg_cron` sender,
   `restAlarm.ts`, the third option in the setting, privacy item; PGlite tests; manual latency
   check.
