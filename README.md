# workout guy

A mobile-first workout tracker, installable as a PWA from Safari. It works offline: data is saved in IndexedDB on the device first, then synced. With a Supabase project configured, you sign in with an emailed code, your programs sync to your account, and a trainer can build programs for clients who log their sets (see [Sync](#sync)). Builds without Supabase skip sign-in and keep everything on the device. There is also an [iPhone app](ios/README.md), where an account is optional.

## Develop

```bash
nvm use              # Node version from .nvmrc
pnpm install
pnpm dev             # http://localhost:5173
pnpm test            # vitest: goal generation, progression, data layer
pnpm e2e             # playwright at 390×844: log a workout, and two phones syncing (builds + previews first)
pnpm typecheck
```

The first time you run the e2e test, install the browser: `pnpm exec playwright install chromium`.

To try it on a phone on the same network: `pnpm dev --host`, then open the printed LAN URL. (The service worker and "add to home screen" only fully work over HTTPS, so use a deploy for real installs.)

## Deploy

It's a static site: `pnpm run build` writes `dist/`. Without the Supabase env vars below it builds a local-only app (no sync code is shipped).

**Cloudflare Pages**
1. Push the repo to GitHub.
2. Cloudflare dashboard → Workers & Pages → Create → Pages → connect the repo.
3. Build command `pnpm run build`, output directory `dist`. Pages uses pnpm because of `pnpm-lock.yaml` and takes the Node version from `.nvmrc`.
4. Or from the CLI: `pnpm dlx wrangler pages deploy dist --project-name workout-guy`.

**Vercel**
1. Import the repo at vercel.com/new. It detects Vite: build `pnpm run build`, output `dist`.
2. Or from the CLI: `pnpm dlx vercel --prod`.

Routing is hash-based (`#/today`), so no SPA rewrite rules are needed.

### Install on iPhone
Open the deployed URL in Safari → Share → **Add to Home Screen**. It opens full-screen and works offline after the first load. A new deploy is picked up automatically on the next launch.

Back up with **account → back up**: one JSON file with every program, logged set, note, weigh-in, timer and setting (for a trainer, every client space too), saved through the share sheet (Save to Files, AirDrop) or downloaded. Safari can clear site data for home-screen apps that go unused for a long time, so do it now and then even with sync on. When nothing has left the phone (no backup, and no sync) for 30 days, the workout tab reminds you; **later** waits a week. Builds without sync also ask the browser to keep the app's storage (`navigator.storage.persist()`) at start; builds with sync ask after each backup. A single program can still go out with its **options → export json**.

## Sync

### One-time Supabase setup
1. Create a project at supabase.com (a separate one from the budget app keeps the two sets of users and data apart).
2. **SQL editor**: paste and run [`supabase/schema.sql`](supabase/schema.sql). It's safe to run again, and re-running it upgrades an older version in place.
3. **Authentication → Emails**: new projects can only edit templates with custom SMTP, so set that up first: [from our own domain](docs/sign-in-email.md), or from Gmail with an app password while trying things out. Then both **Magic Link** and **Confirm signup** must show the code, e.g.
   ```html
   <h2>workout guy sign-in</h2>
   <p>Your code: <strong>{{ .Token }}</strong></p>
   ```
   A home-screen app on iPhone has its own storage, separate from Safari, so a link would sign in the wrong place. She types the code into the app instead.
4. **Authentication → URL Configuration**: set the Site URL to the deployed URL.
5. **Project Settings → API**: copy the project URL and the anon (publishable) key into the deploy's environment variables, then redeploy:
   ```
   VITE_SUPABASE_URL=https://<project>.supabase.co
   VITE_SUPABASE_ANON_KEY=<anon key>
   ```
   The anon key is meant to be public: row-level security keeps each space's data to its members. For local development put the same two lines in `.env.local` (gitignored).

With custom SMTP the email limit starts at 30 an hour (**Authentication → Rate Limits**).

6. **CAPTCHA** (stops scripts from using the sign-in form to send email from your address): create a Turnstile widget in the Cloudflare dashboard (**Turnstile → Add widget**, domain `workout-guy.pages.dev`). In Supabase, **Authentication → Attack Protection → Enable CAPTCHA protection**, provider Turnstile, paste the **secret** key. Add the **site** key to the deploy's environment variables and redeploy:
   ```
   VITE_TURNSTILE_SITE_KEY=<site key>
   ```
   Turn on Supabase's setting and deploy the site key together: with only one of them, nobody can sign in.

7. **Google sign-in** (optional; email codes keep working for everyone):
   1. [Google Cloud Console](https://console.cloud.google.com/) → **Google Auth Platform → Branding**: app name "workout guy", support email, logo, home page `https://workout-guy.pages.dev/`, privacy policy `https://workout-guy.pages.dev/privacy.html`, authorized domain `workout-guy.pages.dev`. **Data Access**: scopes `email`, `profile` and `openid` only. **Audience**: External, then **Publish app** (no Google review is needed for those scopes).
   2. **Clients → Create client** → Web application. Authorized JavaScript origins: `https://workout-guy.pages.dev` (plus any preview address you test on, and `http://localhost:5173` for local development). Authorized redirect URI: the callback Supabase shows on its Google provider page (`https://<project>.supabase.co/auth/v1/callback`).
   3. Supabase **Authentication → Sign In / Providers → Google**: turn it on; **Client IDs** is the client ID itself (ends in `.apps.googleusercontent.com`), plus the client secret. Leave **Skip nonce checks** off.
   4. Supabase **Authentication → URL Configuration → Redirect URLs**: add `https://workout-guy.pages.dev/` (and any preview address, `http://localhost:5173/`).
   5. Deploy environment variables, then redeploy:
      ```
      VITE_GOOGLE_CLIENT_ID=<client id>.apps.googleusercontent.com
      VITE_GOOGLE_SIGN_IN=true
      ```
   With `VITE_GOOGLE_CLIENT_ID`, the sign-in page shows **Google's own button**. Google signs the person in to this site, so its screen names `workout-guy.pages.dev` (or "workout guy" once the branding is verified, below) instead of the Supabase address. The button hands back an ID token that Supabase checks against the client ID and a one-time nonce. `VITE_GOOGLE_SIGN_IN=true` keeps the older redirect as a fallback: a link under the button, and the main button if Google's script can't load. With only `VITE_GOOGLE_SIGN_IN`, you get the redirect alone. Signing in with Google using the same email as an existing account signs in to that account.

   **Showing "workout guy" on Google's screen** needs Google's brand verification (free). In **Google Auth Platform → Verification Center**, verify ownership of `workout-guy.pages.dev` in Google Search Console (the HTML-file method: put Google's file in `public/`), then submit the branding for review. It takes a few days.

   **Testing on a branch**: Cloudflare Pages builds each branch at `https://<branch>.workout-guy.pages.dev`. Preview builds use the **Preview** environment variables, which are set separately from Production. Add that address to the Google client's JavaScript origins and to Supabase's redirect URLs.

8. **Sign in with Apple** (optional, off by default): follow [the setup](ios/docs/apple-sign-in.md#setup) in Apple's developer account and in Supabase, then set `VITE_APPLE_SIGN_IN=true` and redeploy. The secret Supabase needs for it expires every six months.

9. **Exercise library admin** (you): in the SQL editor, make your account the one that reviews suggested exercises:
   ```sql
   insert into public.library_admins (user_id) select id from auth.users where email = 'you@example.com';
   ```
   For an account that hides its email with Apple, use the address the account tab shows. The account tab then shows **review suggestions**. Add more admins the same way; remove one with `delete from public.library_admins where user_id = ...`. **withdraw an exercise** takes an approved one back. To find and block whoever sent it, follow [these steps](docs/shared-library-moderation.md).

### Security
- **Database**: the app reads only the `records` table, and only rows from spaces it belongs to. Nothing can be written directly; every write goes through a function that checks membership and role. `push_records` refuses a push of more than 500 records, or one that would take a space past 100,000. A malformed record, or one over 100 KB, is refused on its own and the rest of the push still lands: the phone keeps it, stops sending it, and lists it on the account screen until it's edited. A change dated more than an hour ahead (a phone whose clock runs fast) is stored with the server's time instead, and the phone takes that copy; a far-future timestamp would otherwise win every later conflict and lock the record.
- **Clients** can log sets, add exercises (and fully edit the ones they added), change goals, add or remove sets, choose which program is current, queued, inactive or ended, and add cycles. On the trainer's exercises the server keeps everything except the set counts; on the trainer's programs it keeps everything except a longer length (never shorter, at most 104 weeks), and a client can't create a program.
- **Invite codes** are 16 hex characters, work for one client, expire after 14 days (the trainer can make a new one), and each account gets 10 wrong guesses an hour. Trainers can have up to 50 clients.
- **Exercise library**: anyone signed in can suggest an exercise: a name (2–60 letters, numbers, spaces and simple punctuation), how it's logged, and muscles and equipment from fixed lists. Nothing else is accepted. Suggestions are seen only by their author until a library admin approves them, and nobody, admins included, can see who suggested what in the app. The project's owner can look it up in the database to [block an abusive sender](docs/shared-library-moderation.md). An exercise someone else suggested has a **report a problem** link, an email with its name and id. Limits: 20 suggestions a day and 100 waiting per account. Deleting an account removes its unapproved suggestions; approved ones stay, unlinked from it.
- **Account records** (body weight, account settings, saved timers) live in `account_records`, apart from any space: only their owner can read them (row-level security), and they're written only through `push_account_records` (the same rules as `push_records`, with 10 KB a record and 20,000 a person). A trainer sees a client's weigh-ins only through `shared_body_entries`, which checks on every call that the caller is that space's trainer, the person is still its client, and they've turned sharing on (`body_shares`). Leaving, being removed or deleting the account ends sharing; deleting the account deletes these records. If another account signs in on a phone whose last session ended without a sign-out there, the last account's records and shown space leave the phone first; whatever it hadn't synced, workouts included, is set aside there and goes up when that account signs in on it again.
- **Leaving**: a client can leave a trainer; a trainer can remove a client (new code) or delete a client's space. **delete account** (account tab) deletes the login, the account's own spaces, and blanks the sets it logged in a trainer's space.
- **On the phone**, records from another device are checked against sane limits (at most 104 weeks, 50 sets…) before they're stored, and so are imported files. Signing out empties the phone.
- **Headers**: the build writes `dist/_headers` for Cloudflare Pages. Its content security policy lets the page talk only to this site, the build's own Supabase project (from `VITE_SUPABASE_URL`), Cloudflare's CAPTCHA and, in builds with `VITE_GOOGLE_CLIENT_ID`, Google's sign-in button. It also blocks framing. Those builds also relax two things for Google's button: inline styles are allowed, since it styles itself that way (scripts stay strict, and styles still can't load anything from other sites), and the cross-origin opener policy becomes `same-origin-allow-popups`, which its sign-in pop-up needs.
- **Privacy policy and support**: `/privacy.html` and `/support.html`, built from `src/legal/`. They cover the web and iPhone apps. When either app stores or sends something new, update the policy and its date, and the iPhone's [privacy manifest](ios/docs/privacy-and-release.md). The contact address is support@integratedsoftware.dev, written in the pages. `vite preview` (so the e2e tests) serves the same headers.
- **Dashboard settings to check** (they aren't in code):
  - **Authentication → URL Configuration**: Site URL and redirect URLs list only `https://workout-guy.pages.dev`.
  - **Authentication → Providers**: email (and Google and Apple, if used) only; anonymous sign-ins and phone off.
  - **Authentication → Email**: email OTP expiry about 600 seconds.
  - Send codes [from our own domain](docs/sign-in-email.md), with a key that can only send from it. Until then, from a Gmail account used only for this app.
  - Two-factor authentication on Supabase, Cloudflare, GitHub, Resend and that Google account.

### Accounts, trainers and clients
- The app opens on a sign-in page. Signing in and creating an account are the same step: enter an email, type the code.
- Right after the first sign-in the account picks a type, once: **for myself** (individual) or **i'm a trainer**. Both have their own programs and can join a trainer; only trainers can add clients (the server enforces it).
- A new account starts empty, with no current program: **create a program** (from scratch or from a template), **import a file**, or **join a trainer**. Imported files land in **inactive** until you make one current. (Phones that ran a build from before accounts had a sample program; it's dropped on sign-in unless sets were logged in it.)
- Programs you make go into your **personal space**, which only you can see. It's created automatically, so your programs follow you to another phone.
- **Training someone** (trainer accounts): account → **switch** (or tap the space name under **workout**) → **+ add a client** → their name. That opens an empty space for them; build their program there. The invite code shows on the account tab until they join; each code works for one client.
- **Assigning a program** (trainer accounts): build programs under **my programs** (switch → **my programs**, which is created the first time if you've only worked in client spaces), then program options → **assign to a client** → pick one or more clients. Each client gets their own copy: new ids, from week 1, no logs, and without start weights unless **keep start weights** is on. It's built on the trainer's phone and sent straight to each client's space, so nothing in the trainer's own space changes, and editing either one later doesn't touch the other. Any program on the phone can be assigned, including one from another client's space. The sheet shows what each client is on now and asks what to do with the copy:
  - **make current**: it's their current program right away. The one it replaces moves to inactive (with its logs), and the sheet says so first.
  - **queue next**: it starts when their current program ends. Anything already queued there moves to inactive. A client with no current program gets it as current.
  - **leave inactive**: it waits under **inactive** until the trainer or the client starts it.
- **Being trained**: **join a trainer** → their code. Your phone switches to the program they built for you.
- **switch** moves between your own programs and each client or trainer. A phone shows one space at a time; switching first syncs this phone's changes, then loads the other space.
- **Roles**: the trainer edits programs; the client sees them read-only and logs sets, and can add a set or an exercise during a workout. Goals still move with the client's logs. The server enforces this (`push_records` refuses days and new programs from a client, and keeps only a longer length from a client's program changes).
- **Settings** (account tab): **units** (lb or kg) for new exercises, programs from the built-in templates (their pound increments become kilogram ones) and weigh-ins, while each exercise keeps the unit it has; how **workout days look on the calendar** (an emoji, or a dot: the theme's accent by default, the text color, or one of twelve colors, bright on dark themes and deeper on light ones so every one shows up in every theme, which a test checks); how the workout tab shows several active programs; and the **theme**. They belong to the account: saved on the phone, and synced to every phone it signs in on, whichever space is showing.
- **Themes**: **system** (follows the phone's light or dark mode), thirteen dark (midnight, the default; graphite; navy; forest; plum; ember; espresso; walnut; cocoa; wine; rosewood; cherry; high contrast) and thirteen light (paper, sand, mist, sage, blush, lilac, cream, parchment, wheat, rose, petal, peony, and daylight, a high-contrast one). Settings shows the theme in use; tapping it opens a sheet with system, your own, and the built-in themes dark or light at a time (it opens on the kind in use), each with a small swatch (page, a card with text, and the accent). A pick applies at once, so the page behind shows it, and the sheet stays open to try another, or **your own**: pick a background, a text color and an accent, start from any built-in theme, and see a sample as you go. Everything else (cards, lines, secondary text, pressed states, text on buttons) is worked out from those three, with secondary text pushed toward the text color when it would be too faint to read on cards. A custom theme is refused if text is under 4.5:1 contrast with the background or the accent under 3:1 (WCAG). Colors are tokens in `src/index.css` (`bg-base`, `text-on-ink`, ...); components never use black, white or fixed grays, so every theme works everywhere. A test reads `index.css` and checks every built-in theme for contrast. The last theme is kept on the phone so the app opens in it.
- **Body weight**: **+ log weight** on the workout tab, or **+ log** in **body weight** on the progress tab: a weigh-in a day (a second one that day replaces it), with body fat % if you track it. The progress tab shows the latest, the 7-day average (the trend that matters, since daily weight swings) and how it moved over 30 days, a chart of the average, and recent weigh-ins (delete with undo). Like settings, it's the person's own and follows the account across spaces.
- **Timers**: **⏱ timers** on the workout tab. Quick **tabata** (20s on, 10s off × 8), **EMOM** (every minute × 10) and **AMRAP** (10 minutes), each adjustable before it starts, or **build a HIIT timer** from blocks (tabata, EMOM, AMRAP, work, rest), each optionally named ("burpees"), gone through a number of times with rest between. Save it to start again; saved timers belong to the account and sync like settings. A timer runs full screen: the accent color while working and the page color while resting, a long beep at each change and short ones over the last three seconds, pause, skip and end, a **+1 round** counter for AMRAP, and the screen kept awake where the browser allows. Times come from the clock, so a phone that sleeps the page catches up when it wakes.
- **Get-ready countdown** (settings: off, 3, 5 or 10 seconds; default 5): before an interval timer or a timed set's timer starts. The rest timer starts straight away.
- **Timers in programs**: an exercise's metric can be **timer**: each set runs its timer and logs how it went: AMRAP, rounds (from the counter) plus extra reps; EMOM, rounds done; tabata, reps in the lowest round; several blocks, the time. Progress charts rounds or reps, and more rounds is a PR.
- **History while writing a program**: the history of the space on the phone (a client's, for a trainer on their space; your own otherwise) sits beside the program editor. Each exercise in the day editor has a line with its last top set, when, and the best ever (or *never done*); adding an exercise offers ones done before, with that line, ahead of the library; the start weight and a set's goal can be filled from the last or best set with one tap (converted to the exercise's unit). An exercise's screen has a card with its records and recent sessions, and **history** in the editor's header opens a sheet with everything, searchable. On a screen 1200px or wider, that panel sits beside the editor instead, on the exercise being edited. History is matched by name, as on the progress tab. A file imported on a client's space goes into that space, so its sets are the client's history too, on both phones.
- **Per side**: an exercise can say its weight is per side (a dumbbell in each hand: the weight of one) and its reps or time are per side (one arm or leg at a time). Goals, logged sets, the logger's steppers and the program editor then show *“25 lb / side × 10 / side”*. Ticked in the exercise form; until then it's guessed from the name ("dumbbell…", "single-arm…", lunges, split squats, side planks, …) and the library's equipment, so existing programs and the templates show it too. Swapping an exercise goes back to the guess. Timers are never per side.
- **Sharing body weight** (clients): account tab → **share my body weight with …** for that trainer. Off by default. The trainer then sees it, read-only, on that client's progress tab; otherwise they're told it isn't shared.
- **Program types**: every program is **strength**, **cardio** or **mobility** (set when creating it from scratch, carried by templates and copies, changeable in the program editor). One program of each type can be active at once, so a strength block, a running plan and a mobility routine run side by side. Making a program current, queueing one next and reopening one all work within its type; changing an active program's type replaces the active one of the new type (after asking). Programs from before types are strength.
- **Several active programs** on the workout tab: **by program** shows a current-program card per type; **combined** shows one list of this week's workouts from all of them, tagged with each program's type and name, unfinished first, each program's suggested next workout marked **up next**. The choice is an account setting (also on the account tab) and only shows when more than one program is active.
- **Program states**: which program is current, which is queued next (and after which), which are inactive and which have ended is synced with the space, so every phone and the trainer agree. Trainer and client can both change it (program options: **make current**, **start it now**, **queue after …**, **take out of the queue**, **end program**); the program's contents stay the trainer's. It lives in a `programStates` record per program, which clients may write. Phones from before this kept the current program as a per-phone setting; it's turned into the space's current program once.
- **Finishing**: when every workout of a program's last week is logged, the workout tab offers **end program** (whatever is queued after it starts; otherwise the report and **start next program**) or **add a cycle** (or several): the program repeats its original length, with goals still progressing from what's logged. Clients can add cycles too: the server lets a client lengthen a program, and nothing else.
- Signing out uploads anything waiting, then clears the phone.

After that it's automatic: sync runs when the app opens, when it comes back to the foreground or back online, every 5 minutes while open, and 2 seconds after any edit. Offline edits wait on the phone (the account tab shows how many) and go up when there's signal. The dot next to **sync** shows the state: green synced, amber saving/offline, red error.

### How sync works
- Each program, day, exercise, planned set and logged set is one row in `records`, scoped to a space. Every local write marks the record dirty (`src/db/db.ts`); sync pushes dirty records, then pulls everything new (the replicator, `src/sync/replicator.ts`; the same loop syncs account records).
- **Last write wins per record**, by the record's `updatedAt`. The server keeps the newer version and tells a device when its push lost, so the device takes the winner. Ties are broken the same way everywhere.
- **Goals set by hand are merged.** A set plan's goal set by hand has its own time (`overrideAt`), so working goals out again on one phone doesn't undo a goal set on another (`docs/adr/0012`). [`supabase/checks/goal-times.sql`](supabase/checks/goal-times.sql) says whether a database does this: paste it into the SQL editor after running `schema.sql`, once someone has signed in.
- Pulls go by a server revision number, not by device clocks, so nothing is missed. The `updatedAt` comparison does use device clocks; phones keep accurate time, but a clock set far wrong would make that device's edits win or lose wrongly.
- Planned sets have ids made from (exercise, week, set number). Two phones that regenerate goals produce the same records instead of duplicates. After pulling a change to structure or logs, a phone regenerates goals, and since generation is deterministic, both phones get the same result.
- If the same set gets logged on both phones while offline, the most recent log is the one shown.
- Undo works across phones: it reverts by writing new versions (and soft deletes) rather than putting old rows back.
- A client whose phone somehow has program edits (an old build, a bug) drops them and reloads the space, so it can't get stuck.

`src/sync/schema.test.ts` runs the real SQL in PGlite (RLS, roles, invite codes, last-write-wins). The e2e sync test runs a trainer and a client in two browser contexts against `e2e/fake-supabase.ts`, a stand-in server that runs the same schema behind the few auth and REST endpoints the app uses (every code is `123456`). To click through sync locally without a Supabase project, start `node e2e/fake-supabase.ts` and run the dev server with `VITE_SUPABASE_URL=http://localhost:54321 VITE_SUPABASE_ANON_KEY=fake`. `e2e/local/` runs against a second build without sync (built into `dist-local`). Each checkout runs the browser tests on its own ports (`playwright.config.ts`), so worktrees can run them at the same time, and `e2e/site.ts` rebuilds only when the app has changed.

Locally, `pnpm e2e` runs only the first group of the 3D demo sweep, which otherwise takes over half an hour of CPU time. After changing a demo, the viewer or the figure, run `pnpm e2e --grep @3d`.

## Using it
- Three tabs: **workout**, **calendar**, **account** (who you're signed in as, which space is showing, sync, sign out).
- **workout** has **current program**, which folds open to one week's workouts (‹ and › step through the weeks, tapping the week lists them all with done ones checked, and **this week** goes back) with the next workout marked **up next**, then **queued**, **inactive** and **past programs**, each folding open to its workouts, **report** and **options** (make current, queue, edit, duplicate, save as template, assign, export, delete). Tap a workout to look it over, then **start workout**, **skip workout**, or **choose another workout**.
- A started workout has a timer at the top (pausing it pauses the rest timer too). Open an exercise and tap **set complete** for each set; adjust weight or reps first if it went differently. Meeting or beating the goal gets a small cheer; misses just go in the report.
- A workout stays open until you **end workout** (open sets are marked skipped), so you can keep going after the plan: **+ add set** on an exercise (this week only) or **+ add exercise** (just this time, or kept in that workout from this week on). **discard workout** clears the sets logged since it started and any one-off exercise. Both can be undone for a few seconds.
- Each finished workout marks its day on the **calendar** (the week strip on the workout tab, or the calendar tab for the month). Finished workouts sync, so a trainer sees a client's calendar. Workouts logged before this existed have no mark.
- **report** (on the current program, or on a past one) shows every logged set against its goal (above, at, below, skipped; warm-up and drop sets are counted apart) and each lift's top-set change. It works mid-program, after it ends, or for one set aside.

## How it works

- `src/domain/` is pure TypeScript, no I/O.
  - `goals.ts` `generatePlans()` computes every set's goal for an exercise across the program and diffs against what's stored. This is the heart of the app and the best-tested part.
  - `progress.ts` works out the current week, the next day, and which weeks are frozen.
- `src/db/` is Dexie (IndexedDB). Every mutation in `repo.ts` runs in a transaction and ends with `regenerate(programId)`.
- `src/ui/` holds the React screens. Navigation is a tiny hash router; sheets are one level deep; destructive actions go through `undoable()`, which diffs the DB before and after and offers a 5s undo.

### Goal rules
- Goal reps (or time) default to the **top** of the range, so "hit the goal" (green) means "earned progression".
- **double progression**: if every set in week *n* is logged done at the top of the range, week *n+1* adds `increment`. Otherwise it repeats. A skipped set counts as a miss. Warm-up and drop sets are left out, and so is a planned drop set that was skipped.
- **fixed increment** adds `increment` every week.
- Progression applies to weight × reps exercises only.
- Goal edits are overrides and are marked "edited":
  - *this week only*: later weeks keep progressing from the generated value.
  - *this week + all future*: later weeks progress from the new value (and later overrides on that set are cleared).
- Weeks before the current week are frozen. So is any week where the exercise has logs. A logged current week still accepts added sets.
- The current week is the first week with an unfinished day. Use "end workout" to skip the rest of a day, or "skip workout" on a workout of the current week to skip all of it ("skip the rest" if some of it is logged): every open set is logged as skipped, nothing goes on the calendar, and the program moves on. A day with no set done reads **skipped**. "unskip workout", or starting it after all, opens the sets again, until a later week has logs.
- Records are never hard-deleted: they get a `deletedAt`. A removed exercise moves to the day's **archived** list and can be restored. Removing a logged set or week keeps its logs.
- **swap** retires the old exercise after its last logged week (history stays under the old name) and puts the new one in its slot.

### Ending a program and starting the next
- **program → end program** freezes it and shows results: the top-set weight in the first vs last logged week for each lift. **reopen program** undoes it. When the last week is fully logged, Today also offers to end it.
- **start next program** (from a finished current program, the results, or a past program's options) copies either the same program or a template. It recommends a start weight for each weighted lift using the last week that lift was logged in the finished program, matched by name (case, spaces and punctuation are ignored):
  - every set at the working weight (the most common weight that week) hit the top of the range → add the increment
  - at least half reached the bottom of the range → repeat the weight
  - otherwise → step back one increment

  Each recommendation shows its reason and that week's sets, and you can change any number before starting.

### Importing the old spreadsheet
**programs → import file** also takes `.xlsx` files laid out like the training sheet:
- **Strength tabs**: one tab per day. Each row block is one exercise (name, sets, rep range), with a set / goal weight / actual weight / reps-or-time column group per week. A weight of `x` means a timed or bodyweight exercise.
- **Circuit tabs**: move/rest times per week plus a `repeat xN` row. These become timed exercises with N rounds.
- **Any other tab** becomes a day whose notes hold the tab's text.

A set with no actual value (an empty cell, or a circuit that was never filled in) is imported as **skipped**, so the program comes in finished.

The file is parsed in the browser. The parser is only loaded when you import one, and the file never leaves the device. The sheet has no dates, so logs get approximate dates from their week numbers. Keep real spreadsheets in `local-assets/`, which is gitignored.

### Exercise library
The built-in catalog has about 740 exercises: names, how they're logged, the muscles they work (main ones first, and how many are main), equipment and whether an entry is a stretch.
- `src/domain/library.ts` holds the hand-written entries: the template exercises and the most common lifts, with **aliases** (other names for the same exercise: "rdl", "ohp") and **related** names (variations that are only search hints: "seated calf raise" finds calf raise). These win over everything else.
- The rest comes from exercise lists (CSV) converted into one JSON file each in `src/data/exercises/`, all in the same format: `{"format": "workout-guy/exercises@1", "source": ..., "exercises": [{"name", "metric", "muscles", "mains", "equipment", "stretch"}]}` (`mains`, how many of the muscles are main ones, is left out when it's 1; `stretch` is left out unless the entry is a stretch or mobility move). Only names, muscles, equipment, how it's logged and whether it's a stretch are kept. `src/domain/catalog.ts` lists the files the app uses (`SOURCES`, earlier ones win) and drops duplicates: of a hand-written name or alias, of one with its equipment in front ("barbell deadlift"), or of an earlier file's entry.
- **Exercise data by [RepDB (repdb.co)](https://repdb.co).** `exercises.json` was made from its free dataset. Its license allows use inside apps as long as this credit is visible, so the account tab shows it too. It doesn't allow publishing the data, or a changed version of it, as a dataset.
- `grid-view.json` was made from the exercise table shared in [this Reddit post](https://www.reddit.com/r/xxfitness/comments/8y0ljg/i_built_a_searchable_database_of_exercises/). Only names, how they're logged, muscles and equipment were taken, no descriptions or pictures.
- **Adding a list**: put the CSV in `local-assets/` and run `pnpm import-exercises local-assets/the-list.csv`. It writes `src/data/exercises/the-list.json` and reports rows it skipped and any muscle or equipment words it didn't recognize (add those to `MUSCLE_WORDS` / `EQUIPMENT_WORDS` in `scripts/import-exercises.ts` and run it again). Columns are found by name (`COLUMNS` in the script), so a list with different headers may need one added there; per-list fixes and rows to leave out go in `FIXES`. Then add the file to `SOURCES`.
- Tests check that names and aliases are unique, that every template exercise is in the catalog, that every converted file is valid and exactly as the converter writes it, and that the muscle and equipment lists match the converter's and `library_clean` in `schema.sql`.

- Typing an exercise name suggests matches from the catalog and the shared library. Picking one fills in the name and how it's logged. Any name can still be typed.
- A new name can go to the **shared exercise library** (on by default when signed in). It's queued on the phone, sent with the next sync, and shows as "waiting for review" for its author until an admin approves it (account tab → **review suggestions**, where the admin can fix the name, metric, muscles and equipment first).
- Swapping an exercise suggests **similar exercises**: logged the same way and working one of the same main muscles.
- **Progress history** files an exercise under its catalog name when it's typed as an alias and logged the same way, so "squat" and "back squat" are one chart. Related names stay apart: a seated calf raise isn't a calf raise for records.
- **Sets per muscle** (progress tab → muscles): each set counts in full for each of the exercise's main muscles and as half for the others it works, one week at a time going back 12 weeks. Warm-ups, cardio and stretches don't count toward muscles (stretches still count in the week's sets and exercises). Sets of exercises the library doesn't know the muscles of are listed as not counted.

### Templates
Nothing is created on first launch. **new program → from a template** offers the built-in templates (`src/db/templates.ts`, kept in code so phones never seed duplicates into a shared space) and any program saved with **save as template**.

A new program, whether from scratch, from a template or with **start next program**, is first a **draft**: **next: edit program** opens it in the program editor, where days, exercises, weeks and the name can all be changed. **create program** at the bottom makes it a real program, with **make it my active program** (on by default) deciding whether the workout tab switches to it; if not, it waits under inactive. Drafts stay out of program lists and are never active. An unfinished draft is listed on the new program screen to continue or discard. Drafts sync like any program, so one started on a phone can be finished on another.

**strength + cardio, 5 days** (6 weeks) follows the structure of the original training sheet: three full-body strength days, an open cardio day, and a circuit day.
- Weighted lifts use double progression, +5 lb, 3 sets, 90s rest.
- No start weights: they're personal. Type the weight on the first set; later sets and weeks build from what you log. Or set them in the program editor.
- Planks and hollow-body holds are timed (4 sets, 60s rest). Glute hyperextension is reps-only.
- Cardio a is one timed block, 20–45 minutes.
- Cardio b is ten moves at 4 × 45s with 15s rest; the day's note explains the circuit and shows at the top of the workout.

Tests use their own fixed program (`src/db/testFixtures.ts`), so templates can change without breaking them. `src/db/templates.test.ts` checks every built-in template: every day has exercises, there are no start weights, and everything it creates passes the same checks as synced data.
