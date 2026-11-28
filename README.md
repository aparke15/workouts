# lift log

A mobile-first workout tracker, installable as a PWA from Safari. Local-first: all data lives in IndexedDB on the device and works offline. (Sync with Supabase is phase 2; see `workouts-plan.md`.)

## Develop

```bash
npm install
npm run dev          # http://localhost:5173
npm test             # vitest: goal generation, progression, data layer
npm run e2e          # playwright: log-a-workout flow at 390×844 (builds + previews first)
npm run typecheck
```

The first time you run the e2e test, install the browser: `npx playwright install chromium`.

To try it on a phone on the same network: `npm run dev -- --host`, then open the printed LAN URL. (The service worker and "add to home screen" only fully work over HTTPS, so use a deploy for real installs.)

## Deploy

It's a static site: `npm run build` writes `dist/`. No env vars needed for phase 1.

**Cloudflare Pages**
1. Push the repo to GitHub.
2. Cloudflare dashboard → Workers & Pages → Create → Pages → connect the repo.
3. Build command `npm run build`, output directory `dist`.
4. Or from the CLI: `npx wrangler pages deploy dist --project-name lift-log`.

**Vercel**
1. Import the repo at vercel.com/new. It detects Vite: build `npm run build`, output `dist`.
2. Or from the CLI: `npx vercel --prod`.

Routing is hash-based (`#/today`), so no SPA rewrite rules are needed.

### Install on iPhone
Open the deployed URL in Safari → Share → **Add to Home Screen**. It opens full-screen and works offline after the first load. A new deploy is picked up automatically on the next launch.

Back up regularly with **programs → ⋯ → export json**: Safari can clear site data for home-screen apps that go unused for a long time, and until phase 2 sync there's no other copy.

## How it works

- `src/domain/` is pure TypeScript, no I/O.
  - `goals.ts` `generatePlans()` computes every set's goal for an exercise across the program and diffs against what's stored. This is the heart of the app and the best-tested part.
  - `progress.ts` works out the current week, the next day, and which weeks are frozen.
- `src/db/` is Dexie (IndexedDB). Every mutation in `repo.ts` runs in a transaction and ends with `regenerate(programId)`.
- `src/ui/` holds the React screens. Navigation is a tiny hash router; sheets are one level deep; destructive actions go through `undoable()`, which diffs the DB before and after and offers a 5s undo.

### Goal rules
- Goal reps (or time) default to the **top** of the range, so "hit the goal" (green) means "earned progression".
- **double progression**: if every set in week *n* is logged done at the top of the range, week *n+1* adds `increment`. Otherwise it repeats. A skipped set counts as a miss.
- **fixed increment** adds `increment` every week.
- Progression applies to weight × reps exercises only.
- Goal edits are overrides and are marked "edited":
  - *this week only*: later weeks keep progressing from the generated value.
  - *this week + all future*: later weeks progress from the new value (and later overrides on that set are cleared).
- Weeks before the current week are frozen. So is any week where the exercise has logs. A logged current week still accepts added sets.
- The current week is the first week with an unfinished day. Use "finish workout" to skip the rest of a day.
- Records are never hard-deleted: they get a `deletedAt`. A removed exercise moves to the day's **archived** list and can be restored. Removing a logged set or week keeps its logs.
- **swap** retires the old exercise after its last logged week (history stays under the old name) and puts the new one in its slot.

### Ending a program and starting the next
- **program → end program** freezes it and shows results: the top-set weight in the first vs last logged week for each lift. **reopen program** undoes it. When the last week is fully logged, Today also offers to end it.
- **start next program** (from Today, the results, or programs → ⋯) copies either the same program or a template. It recommends a start weight for each weighted lift using the last week that lift was logged in the finished program, matched by name (case, spaces and punctuation are ignored):
  - every set at the working weight (the most common weight that week) hit the top of the range → add the increment
  - at least half reached the bottom of the range → repeat the weight
  - otherwise → step back one increment

  Each recommendation shows its reason and that week's sets, and you can change any number before starting.

### Importing the old spreadsheet
**programs → import file** also takes `.xlsx` files laid out like the training sheet:
- **Strength tabs**: one tab per day. Each row block is one exercise (name, sets, rep range), with a set / goal weight / actual weight / reps-or-time column group per week. A weight of `x` means a timed or bodyweight exercise.
- **Circuit tabs**: move/rest times per week plus a `repeat xN` row. These become timed exercises with N rounds.
- **Any other tab** becomes a day whose notes hold the tab's text.

A set with no actual value (an empty cell, or a circuit that was never filled in) is imported as **skipped**, so the program comes in finished and Today offers to end it.

The file is parsed in the browser. The parser is only loaded when you import one, and the file never leaves the device. The sheet has no dates, so logs get approximate dates from their week numbers. Keep real spreadsheets in `local-assets/`, which is gitignored.

### Seed data
On first launch it creates **current program (template)** from the plan, plus an active **current program** copied from it. Assumptions I made where the plan didn't say:
- Weighted lifts use double progression, +5 lb, 90s rest.
- Romanian deadlift and lat pulldown have no start weight. Set one in the program editor, or just log what you lift: the logger prefills your last weight.
- Glute hyperextension is reps-only, and plank is timed (4 × 30–45s).
- The cardio days each have one placeholder timed exercise. Strength b and c are empty placeholders.
- Overhead press is seeded at 145 as written in the plan. The training sheet shows 45 for OHP and 145 for hip thrust, so the plan probably mixed them up. For a real start, use **start next program** after importing the sheet.
