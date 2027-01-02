# iPhone recovery rehearsal and real-phone checklist

For #116 and #118 to #123. This page has three parts:

- [Repeatable offline comparison](#repeatable-offline-comparison) runs on a
  computer and checks that no data changes between web and iPhone.
- [Real-phone checklist](#real-phone-checklist) covers what only a phone can
  show, in eight sittings.
- [Performance budgets](#performance-budgets) has the limits for #116 and
  says how to measure them.

**Never use the phone that holds your real workouts for any of this, and never
sign in with your real account.** Restoring a test file merges test workouts, a
weigh-in and settings into whatever is on the phone. Several checks delete the
app or its data.

## Repeatable offline comparison

On a Mac with the repository dependencies and Xcode installed, run
`bash ios/scripts/cutover.sh` from the repository root. Save the Git revision,
Xcode version, command output and six file digests. The script prints a new
temporary directory and leaves the files there for inspection. It requires
no account, device access or server. To generate only the three inputs on
another machine, set `WORKOUT_CUTOVER_DIR` to a new empty directory and run
`pnpm exec vitest run scripts/ios-library/cutover.test.ts`.

| File | Completed weeks | Completed sessions | Logged sets | Open sets | SHA-256 starts with |
| --- | ---: | ---: | ---: | ---: | --- |
| eight-weeks.json | 8 | 24 | 360 | 45 | `bf8effaece07` |
| one-year.json | 52 | 156 | 2,340 | 45 | `cd866e368ea7` |
| offline-100.json | 0 | 0 | 0 | 100 | `dfd7732dc06f` |

The digests are from two runs at `09bd19d` on Windows. They change when the
generator or the backup format does.

Each history has three days per week, a further untrained week, a manual
22.5 kg goal at the start of each new day in that week, and three deleted
first-week notes. Each file has one synthetic 72.5 kg entry and kg settings.

1. The [web test](../../scripts/ios-library/cutover.test.ts) generates the files,
   restores each twice in a fresh IndexedDB and checks every exported row.
   A repeated restore must write zero rows.
2. The [native replay](../../ios/WorkoutKit/Tests/WorkoutDomainTests/CutoverReplay.swift)
   restores the same files with account rows included, repeats the restore,
   reopens SQLite and compares all records and pending set counts.
3. The native replay also logs the 100 slots offline in separate transactions,
   reopens the store after set 50, finishes the workout and checks that 100
   sets and one workout await sync. It exports all three databases.
4. A fresh web database restores each Swift export twice. Check identical
   histories and the 100 distinct plan slots with exact actuals and session
   duration. The test checks data integrity. It cannot time an app launch,
   validate signing or simulate a phone locking.

## Real-phone checklist

| Sitting | You need | Can it run now? |
| --- | --- | --- |
| [1. Training with no connection](#sitting-1-training-with-no-connection) | One phone | Yes |
| [2. Rest timer, lock screen and sounds](#sitting-2-rest-timer-lock-screen-and-sounds) | One phone, and another to call it | Yes |
| [3. VoiceOver, large text and typing](#sitting-3-voiceover-large-text-and-typing) | The smallest phone you can get | Yes. 3.3 waits for the large-text fix to **Log set** |
| [4. Files, backup and recovery](#sitting-4-files-backup-and-recovery) | One phone and a computer | Yes. 4.9 needs a TestFlight build |
| [5. Upgrade and speed](#sitting-5-upgrade-and-speed) | The oldest phone that runs iOS 18, and a current one | 5.4 to 5.6 and run B of 5.1, yes. The others need a build with the new bundle ID |
| [6. Sign-in and sync](#sitting-6-sign-in-and-sync) | One phone and a web browser | After #120, on a build for a disposable project |
| [7. Trainer and client](#sitting-7-trainer-and-client) | Two devices, one of them an iPhone | After #122 |
| [8. Go or no-go](#sitting-8-go-or-no-go) | The results above | Last |

### Before you start

- **Phone.** Use a test phone with nothing real on it. iOS 18 runs on the
  iPhone XR, XS and SE (2nd generation) and anything newer.
- **Build.** Install a Release build from a commit you write down. A build
  signed with a free Apple account stops opening after
  [7 days](https://developer.apple.com/help/account/basics/about-your-developer-account/).
  Install it again over the old one. Deleting the app deletes its workouts.
- **Bundle ID.** Version 1 uses `dev.integratedsoftware.workoutguy`. Test builds
  used `com.aparke15.WorkoutGuy`. To iOS these are two different apps, each with
  its own workouts. Check which one you're installing. **Until the company's
  team exists, use `dev.integratedsoftware.workoutguy.test`** wherever a sitting
  says "the new bundle ID":
  [never sign the final ID with a personal team](../../ios/docs/privacy-and-release.md#the-final-id-waits-for-the-companys-team).
  Sitting 8 needs the final ID.
- **Fresh install** below means: delete the app from the test phone, then
  install the build.
- **Test files.** Generate the three files [above](#repeatable-offline-comparison)
  and copy them to Files → On My iPhone. Each has its own current program, so
  restore each one into a fresh install. Their rest time is 0, so sitting 2
  makes its own workout.
- **Results.** Copy a sitting into a comment on #123 and fill it in there,
  where the boxes can be ticked. The repository and its issues are public:
  leave out names, email addresses, codes and anything from a real account.
- **Repeats.** A pass counts until the code it covers changes. Always repeat
  1.1, 2.1, 5.1, 5.3 and 5.5 on the release build.
- **Button names** are from `main` at `09bd19d`. Sitting 6 uses the names on
  the #120 branches. Later work may rename some.

**Stop testing** if a set is lost or doubled, if anything from another account
shows even for a moment, or if a restore fails or changes the wrong records.
Leave the phone as it is, write down your last steps and open an issue. Don't
install that build anywhere else until it's explained.

### Sitting 1: training with no connection

W1, W3 and W4 in [workout acceptance](iphone-workout.md), for #116, #118 and
#121. Do the checks in order, because each one carries on from the last. Stay
in Airplane Mode with Wi-Fi off the whole time.

| Date | Phone | iOS version | Commit |
| --- | --- | --- | --- |
| | | | |

#### 1.1 First launch

**Setup.** Fresh install. For a build signed with a free Apple account, trust
the developer in Settings → General → VPN & Device Management while you're
still online. Then turn on Airplane Mode and check that Wi-Fi is off.

1. Open the app for the first time.
2. Open all four tabs: Workout, Progress, Calendar and Account.

**Expect.** Workout shows **New Workout** and **New Program**. Every tab opens,
with no errors. Nothing asks to send notifications.

- [ ] Passed. What happened:

#### 1.2 Make a program

**Setup.** Carry on from 1.1. In Account choose **kg**. Until you do, new
exercises start in lb with an increment of 5.

1. Tap **New Program** → **From scratch**. Name it "Test A", set 4 weeks and
   tap **Next: edit program**.
2. Add "Day 1" and "Day 2" with **Add day** and **Save day**.
3. Under Edit days, open Day 1 and tap **Add exercise**. Add "Bench press" with
   a starting weight of 60, then "Barbell row" with 50. In Day 2 add "Back
   squat" with 80. Check that each one has kg, 3 sets, 8-12 reps, 90 seconds of
   rest, double progression and an increment of 2.5.
4. Choose **Make current** and tap **Create program**.
5. On the Workout tab open Day 1. Under Bench press tap **Superset with next**,
   then **Set manual goal**. For set 1 enter 62.5 and 10, leave **Apply to
   future weeks** off and tap **Save goal**.
6. Under Barbell row tap **Edit**. Check that the form has the values from step
   3, add the note "Elbows in" and tap **Save exercise**.

**Expect.** After step 6 it says "Barbell row changed." and offers Undo. Day 1
shows the two exercises as a superset. Bench press shows 62.5 kg × 10, then
60 kg × 12 twice. Barbell row shows 50 kg × 12 three times.

- [ ] Passed. What happened:

#### 1.3 Log a round, undo and force-quit (W1)

**Setup.** Carry on from 1.2.

1. Start Day 1. Log Bench press at 62.5 × 12, then Barbell row at 50 × 12.
2. Tap **Undo last set**, then log the row again.
3. Force-quit the app and open it again.
4. Log the rest: Bench press at 60 × 12 twice, Barbell row at 50 × 12 and then
   50 × 10.
5. Tap **Finish workout**, then look at week 2 with the week arrows.

**Expect.** The app moves between the two exercises after each set. Undo takes
back only the row. After reopening, the workout is still running with the same
two sets. The count ends at "6 of 6 sets logged". Week 2 shows Bench press at
62.5 kg × 12 and Barbell row still at 50 kg × 12.

- [ ] Passed. What happened:

#### 1.4 Swap, give back and discard (W3)

**Setup.** Carry on from 1.3.

1. Start Day 2 and log one Back squat set at 80 × 12.
2. Tap **Swap for today**, pick another exercise and save. Then tap **Give back**.
3. Swap again and log one set of the replacement.
4. Tap **Workout options** → **Discard workout** → **Discard**.

**Expect.** After the swap the two open sets belong to the replacement and the
logged squat set stays where it was. **Give back** returns them. After
discarding, Day 2 has three open squat sets again, and Day 1's six sets are
still logged.

- [ ] Passed. What happened:

#### 1.5 A one-off workout (W3)

**Setup.** Carry on from 1.4.

1. Tap **New Workout** → **Start blank workout**. Add an exercise, write a
   workout note, log every set and finish.
2. Open Calendar and tap today.
3. Tap **New Workout** and pick the same workout under "Start like an earlier
   workout". Look at it, then discard it.
4. Open Calendar again.

**Expect.** Calendar lists the workout as "One-off". The repeat has the same
exercise with nothing logged and no note. Discarding it leaves only the first
one on the calendar.

- [ ] Passed. What happened:

#### 1.6 Finish early, fix the times and delete (W4)

**Setup.** Carry on from 1.5.

1. Start Day 2 and log one set. Tap **Workout options** → **Finish early**, then
   tap **Finish and skip** twice as fast as you can.
2. In Calendar tap the workout. Set **Started** to 11:40 PM yesterday, **Ended**
   to 12:20 AM today and **Active minutes** to 35. Save.
3. Open it again. Set **Started** to 11:00 PM and **Ended** to 11:55 PM, both
   yesterday. Save, force-quit and reopen.
4. Open it once more and tap **Delete workout**. Force-quit and reopen.

**Expect.** There's one finished workout, not two. After step 2 it stays under
today with 35:00, because a workout counts on the day it ended. After step 3
it's under yesterday. After step 4 the workout is gone, but its set isn't:
Calendar shows Day 2 with "1 set logged" under today.

- [ ] Passed. What happened:

#### 1.7 Restart the phone during a workout

**Setup.** Carry on from 1.6.

1. Start any workout and log one set. As soon as the next set shows, force the
   phone to restart: press volume up, press volume down, then hold the side
   button until the Apple logo shows.
2. Unlock the phone and open the app.

**Expect.** The workout is still running with its set logged. The stopwatch
includes the time the phone was off.

- [ ] Passed. What happened:

### Sitting 2: rest timer, lock screen and sounds

W2 in [workout acceptance](iphone-workout.md), for #118 and #121. You also need
music on the phone and a second phone to call it.

| Date | Phone | iOS version | Commit |
| --- | --- | --- | --- |
| | | | |

**Setup for the sitting.** Fresh install. Tap **New Workout** → **Start blank
workout**, then **Add exercise for today**: "Back squat", starting weight 80, 10
sets, 60 seconds of rest. Add more sets with **Add set** if you run out.

#### 2.1 Allow alerts and lock the phone

**Setup.** Silent mode off, no Focus on.

1. Log a set. Tap **Enable rest alerts**, then **Allow**.
2. When that rest is over, log another set and lock the phone straight away.
3. When the alert arrives, unlock the phone and open the app.

**Expect.** The app says "Rest alerts enabled". One minute after the set, the
locked phone shows "Rest complete" with a sound, once. In the app the next set
is ready and nothing was logged for you. The alert is gone from Notification
Center.

- [ ] Passed. What happened:

#### 2.2 In another app

**Setup.** Carry on from 2.1.

1. Log a set, then open another app.
2. When the alert arrives, tap it.

**Expect.** One banner with a sound. Tapping it opens the workout.

- [ ] Passed. What happened:

#### 2.3 Force-quit during a rest

**Setup.** Carry on from 2.2.

1. Log a set, force-quit the app and wait.
2. Log another set, force-quit, and open the app again after 20 seconds.

**Expect.** In step 1 the alert arrives once, although the app is closed. In
step 2 the countdown shows about 40 seconds, not 60.

- [ ] Passed. What happened:

#### 2.4 Pause and dismiss

**Setup.** Carry on from 2.3.

1. Log a set. After 20 seconds tap **Pause workout** and lock the phone for two
   minutes.
2. Unlock, tap **Resume workout** and lock the phone again.
3. Log another set, tap **Dismiss rest** and lock the phone for two minutes.

**Expect.** No alert while the workout is paused. After resuming, the countdown
carries on from about 40 seconds and one alert arrives. No alert after
dismissing.

- [ ] Passed. What happened:

#### 2.5 Eight active minutes (W2)

**Setup.** Finish or discard the workout. Have a clock with seconds at hand.

1. Start a workout. After 3 minutes tap **Pause workout** and lock the phone.
2. Unlock, force-quit the app and open it again.
3. Two minutes after you paused, tap **Resume workout**.
4. Five minutes later, finish it. Open it from Calendar.

**Expect.** It's still paused after reopening. The finished workout shows 8
active minutes, give or take a few seconds.

- [ ] Passed. What happened:

#### 2.6 Alerts turned off

**Setup.** Start another workout with 60 seconds of rest.

1. In Settings → Notifications → workout guy, turn off Allow Notifications.
2. Log a set, lock the phone for a minute, then open the app.
3. Turn notifications back on and return to the app.
4. On a fresh install, tap **Enable rest alerts** and choose **Don't Allow**.

**Expect.** In steps 2 and 4 the app says "Rest alerts are off in Settings. The
timer still works here." No alert arrives, and the timer is right when you come
back. After step 3 it says "Rest alerts enabled".

- [ ] Passed. What happened:

#### 2.7 Silent mode and Focus

**Setup.** Alerts on.

1. Turn on silent mode. Log a set and lock the phone.
2. Turn silent mode off and Do Not Disturb on. Log a set and lock the phone.

**Expect.** With silent mode the alert shows without a sound. With Do Not
Disturb it waits in Notification Center. The countdown is right both times.

- [ ] Passed. What happened:

#### 2.8 Rest ends with the app open

**Setup.** Alerts on, app open, phone lying on a bench or the floor.

1. Log a set and look away until the rest is over.
2. Play music and log another set. Wait for the end of the rest.
3. Turn on silent mode and log another set. Wait again.
4. Log a set, tap **+15 sec** twice and **−15 sec** once, then lock the phone.
5. Log a set and lock the phone. Open the app after the alert.
6. Log a set and tap **Dismiss rest**. Log another and tap **Pause workout**.
   Wait a minute each time.
7. Turn on VoiceOver and log a set. Wait for the end of the rest.

**Expect.** In step 1 you hear three beeps and the phone vibrates three times,
once for the rest. No banner appears. In step 2 the music keeps playing under the
beeps. In step 3 it only vibrates. In step 4 the alert comes 75 seconds after the
set, not 60. In step 5 you get the alert, and nothing more when you open the app.
Nothing happens in step 6. In step 7 VoiceOver says "Rest complete". Write down
whether you noticed the end of the rest from where you normally put the phone.

- [ ] Passed. What happened:

#### 2.9 Interval timers

**Setup.** Play music. Set Auto-Lock to 30 seconds in Settings → Display &
Brightness.

1. On the Workout tab open Timers and start a Tabata.
2. Leave the phone alone for a full minute.
3. Turn silent mode on for two rounds, then off.
4. Lock the phone for a minute, then unlock it.

**Expect.** The screen stays on while the timer runs. Cues play over the music
without stopping it, and silent mode mutes them. The timer is silent while the
phone is locked. After unlocking it's in the right round, and it doesn't play
the cues you missed.

- [ ] Passed. What happened:

#### 2.10 Timed sets and a phone call

**Setup.** In a workout add an exercise with the **Time** metric, 60s.

1. Tap **Start timer**, lock the phone for 20 seconds, unlock and tap
   **Stop timer**.
2. Start it again. Call the phone, answer, talk for 20 seconds and hang up.
   Stop the timer.
3. Do the same call during an interval timer.

**Expect.** The seconds match real time, call included. Cues work again after
the call. Nothing is logged until you tap **Log set**.

- [ ] Passed. What happened:

#### 2.11 Change the clock

**Setup.** In a new workout add an exercise with 600 seconds of rest. Turn off
Set Automatically in Settings → General → Date & Time.

1. Log a set and scroll until you can't see the timer. Move the clock 11 minutes
   forward and go back to the app without scrolling. Then scroll to the timer.
2. Move the clock back 11 minutes and open the app again. Leave it for ten
   minutes with the phone locked.
3. Tap **Pause workout**. Move the clock back 10 minutes. Resume and finish.
4. Turn Set Automatically back on.

**Expect.** After step 1 the app says "Rest complete". An alert may come as the
clock jumps, but only one. After step 2 it still says "Rest complete", and no
other alert arrives. In step 3 the app asks you to correct the active time
instead of saving a wrong one.

- [ ] Passed. What happened:

### Sitting 3: VoiceOver, large text and typing

For #121. Use the smallest phone you can get, such as an iPhone SE.
[Personal coverage](iphone-personal-coverage.md) lists the screens these checks
stand for. A problem that stops someone logging or recovering a workout blocks
the release.

| Date | Phone | iOS version | Commit |
| --- | --- | --- | --- |
| | | | |

#### 3.1 A whole workout with VoiceOver

**Setup.** Make "Test A" from 1.2, without the goal set by hand. Turn on
VoiceOver in Settings → Accessibility, then turn off the screen with a
three-finger triple tap.

1. Start Day 1. Change the weight and reps, log a set and undo it.
2. Swap an exercise, give it back, pause, resume and write a workout note.
3. Log every set and finish.

**Expect.** You can do all of it without looking. Every control says what it
is, and the order makes sense. Saving, undo and errors are spoken.

- [ ] Passed. What happened:

#### 3.2 The other screens with VoiceOver

**Setup.** Restore `eight-weeks.json` into a fresh install. VoiceOver on, screen
visible.

1. Workout: the week picker, setting a goal, editing a program, moving a day up
   or down, templates and timers.
2. Progress: a chart, the records, the muscle map and a how-to with its demo.
3. Calendar: a trained day and its workout times.
4. Account: preferences, themes, Backups and Program files.

**Expect.** Nothing is unlabeled or out of reach. Charts read out their values.
The muscle map can be used from its list. The demo says which exercise and
angle it shows.

- [ ] Passed. What happened:

#### 3.3 The largest text

**Setup.** In Settings → Accessibility → Display & Text Size → Larger Text, turn
on the larger sizes and drag the slider to the end.

1. Do a whole workout, with a swap, a note and a correction.
2. Go through each tab, and open Programs, Timers, Backups and a how-to.
3. Turn the phone sideways during the workout.

**Expect.** Nothing is cut off or overlaps. You can reach and read **Log set**,
the weight and the reps, with the keyboard open and closed.

- [ ] Passed. What happened:

#### 3.4 Typing with one hand

**Setup.** Normal text size. In Settings → General → Language & Region choose a
region that writes 62,5, such as Germany.

1. In a workout tap the weight and type 62,5 straight away. Tap it again to
   place the cursor. Log the set.
2. Check that set in the workout, in Progress and in the CSV export.
3. Type a weigh-in of 72,5.
4. Switch the region back and look at both again.

**Expect.** The first tap selects the whole number, so typing replaces it. The
weight is 62.5 everywhere, never 625 or 62. You can close the keyboard without
stretching.

- [ ] Passed. What happened:

#### 3.5 Double taps

**Setup.** Any program.

1. Double-tap as fast as you can: **Log set**, **Finish workout**, **Save
   exercise**, **Create program** and the weigh-in's save button.

**Expect.** One set, one workout, one exercise, one program, one weigh-in.

- [ ] Passed. What happened:

#### 3.6 Motion, contrast and color

**Setup.** `eight-weeks.json` restored, theme set to **System**.

1. Turn on Reduce Motion and open an exercise demo.
2. Turn on Increase Contrast and go through each tab.
3. During a workout switch between light and dark in Control Center.
4. Turn on Color Filters → Grayscale and look at a finished workout, the muscle
   map and a chart.

**Expect.** The demo starts paused. Text stays readable, and the screen changes
with the phone without losing what you typed. You can still tell logged, missed
and skipped sets apart without color.

- [ ] Passed. What happened:

#### 3.7 Charts and demos by hand

**Setup.** Restore `one-year.json` into a fresh install. Airplane Mode on.

1. Drag along an exercise chart and the body weight chart.
2. Tap weeks in the weekly charts and muscles on both figures.
3. Play an exercise demo for five minutes. Turn it with your finger.

**Expect.** Charts follow your finger without scrolling the page. The demo runs
smoothly and the phone doesn't get hot.

- [ ] Passed. What happened:

#### 3.8 Midnight

**Setup.** Do this late in the evening, with Auto-Lock off.

1. Start a workout before midnight, log a set and leave the app open.
2. After midnight log another set and finish. Look at Calendar and Progress.

**Expect.** The workout is under the new day. Today moves in Calendar without
restarting the app. Weeks start on Sunday, so on a Saturday night the new week's
totals start with this workout too.

- [ ] Passed. What happened:

### Sitting 4: files, backup and recovery

B1 to B4 in [transfer and sync](iphone-transfer-sync.md), for #119. For the web
half, run `pnpm dev` in a checkout without a `.env` file and open it in a
private window. It should open on the workout tab. If it shows a sign-in page,
it's connected to a real server: stop.

| Date | Phone | iOS version | Commit |
| --- | --- | --- | --- |
| | | | |

#### 4.1 Restore from On My iPhone, offline

**Setup.** Fresh install, `one-year.json` in Files → On My iPhone, Airplane
Mode on.

1. Tap Account → **Backups** → **Restore from Files** and choose the file.
2. Choose **Include account records**, turn on **This is my backup**, then tap
   **Restore records** → **Restore**.
3. Restore the same file again.

**Expect.** The preview lists 1 program, 2,340 sets and 1 weigh-in. A year of
workouts shows in Progress and Calendar. The second time the button says
"Nothing to restore".

- [ ] Passed. What happened:

#### 4.2 iCloud Drive and another provider

**Setup.** Carry on from 4.1, online. Add iCloud Drive and one other provider,
such as Google Drive or Dropbox, to the Files app.

1. **Export to Files** to each of them, and restore from each.
2. Start an export and a restore, and cancel each one in the Files window. Start
   a restore again and cancel it at the preview.
3. Remove the iCloud Drive file's download, turn on Airplane Mode and try to
   restore it.

**Expect.** The exported files open on a computer. Cancelling changes nothing
and shows no error. The file that isn't downloaded gives a clear message, and
works once you're online.

- [ ] Passed. What happened:

#### 4.3 iPhone to web and back

**Setup.** Carry on from 4.2 in Airplane Mode.

1. Log a workout with a note. Set a goal by hand. Delete an earlier workout.
2. Export to Files, then copy the file to the computer.
3. On the web open account → **restore**, choose the file and restore it. Then
   restore it again.
4. On the web tap **back up**, copy that file to the phone and restore it there.

**Expect.** The web shows the same sets, notes, goals and dates, and the deleted
workout stays deleted. Both the second web restore and the restore on the phone
say there's nothing to restore.

- [ ] Passed. What happened:

#### 4.4 Force-quit during a restore

**Setup.** Fresh install.

1. Restore `one-year.json` and force-quit the app the moment you tap
   **Restore**.
2. Open the app and look at Progress. Restore the file until it finishes.

**Expect.** You see either no training or the whole year, never part of it. The
next restore finishes normally.

- [ ] Passed. What happened:

#### 4.5 Wrong and damaged files

**Setup.** Put three files on the phone: a copy of `eight-weeks.json` with its
second half deleted in a text editor, a program exported from **Program files**,
and any text file renamed to end in `.json`.

1. Try to restore each one in **Backups**.

**Expect.** Each gets a message that says what's wrong. Nothing on the phone
changes.

- [ ] Passed. What happened:

#### 4.6 Program files and spreadsheets

**Setup.** From the repository root, write the tests' sample workbook and copy
it to the phone:

```sh
node -e "const c=require('./ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/files-settings.json');require('fs').writeFileSync('sample.xlsx',Buffer.from(c.sheet.xlsx,'base64'))"
```

1. In Account → **Program files** export a program with training. Import that
   file again.
2. Import `sample.xlsx`.

**Expect.** Each import shows a review first and adds a separate copy with its
history. Your current program doesn't change.

- [ ] Passed. What happened:

#### 4.7 The spreadsheet of every set

**Setup.** A workout with a note that has a comma, a quote and a line break in it.

1. Tap Account → **Export every set (CSV)** and save it.
2. Open it in Numbers and in Excel or Google Sheets.

**Expect.** Every logged or skipped set has its own row, oldest first. The note
stays in one cell. Weights and dates are right.

- [ ] Passed. What happened:

#### 4.8 Delete a program and get it back

**Setup.** `eight-weeks.json` restored.

1. Open Programs from the Workout tab, delete the program, then tap **Undo**.
2. Delete it again, wait until **Undo** is gone, force-quit and reopen.
3. On the Workout tab open **Recently deleted** and restore it.

**Expect.** Both times the program comes back with its workouts in Calendar and
its history in Progress.

- [ ] Passed. What happened:

#### 4.9 Restore the whole phone

**Setup.** A TestFlight build. iOS brings apps back by downloading them again,
which it can't do for one installed from Xcode. Have a workout in progress.

1. Back up the test phone to a computer. Restore that backup on a second test
   phone, or erase the first one and restore it there.
2. Open the app.

**Expect.** All workouts are there, with the one in progress. Once accounts are
in, a second phone asks for the same account again before it shows anything,
because a saved sign-in doesn't move between phones. Changes that weren't sent
yet are still there after signing in.

- [ ] Passed. What happened:

### Sitting 5: upgrade and speed

For #116 and #123. Run 5.4 to 5.6 on the oldest phone that runs iOS 18 and on a
current one.

| Date | Phone | iOS version | Old commit | New commit |
| --- | --- | --- | --- | --- |
| | | | | |

#### 5.1 Update without losing anything

**Setup.** iOS updates an app in place only when the bundle ID and the signing
team stay the same, so there are two updates to check:

| Run | Old build | New build |
| --- | --- | --- |
| A. Version 1 and its updates | The last build testers had. Until there is one, `09bd19d` with the new bundle ID | The release build |
| B. A phone that still has the old app | `09bd19d` | The commit you want to install, with the old bundle ID |

To build a commit with the other ID, add `WORKOUT_BUNDLE_ID=` and that ID to the
`xcodebuild` command. Don't commit it. Older commits, such as `09bd19d`, ignore
that setting. For those use `PRODUCT_BUNDLE_IDENTIFIER=`, which also renames
WorkoutKit's resource bundle. Check the ID in the built app's Info.plist.

Install the old build fresh, restore `one-year.json`, log a workout and set a goal
by hand.

1. Export a backup as `before.json`.
2. Install the new build over the old one. Turn on Airplane Mode, then open it.
3. Export a backup as `after.json`. Compare the two on a computer:

```sh
node -e "const [a,b]=process.argv.slice(1).map(f=>{const j=JSON.parse(require('fs').readFileSync(f,'utf8')),m=new Map();for(const [w,g] of [...j.spaces.map(s=>[s.name,s.records]),['account',j.account]])for(const k in g)for(const r of g[k])m.set([w,k,r.id].join(' / '),JSON.stringify(r));return m});const d=[...new Set([...a.keys(),...b.keys()])].filter(k=>a.get(k)===b.get(k)?0:1);console.log(d.length?d.join('\n'):'same: '+a.size+' records')" before.json after.json
```

**Expect.** The app opens on your workouts without a setup screen or an error.
The command prints `same` and the number of records. If it lists records
instead, they differ or are missing: explain every one. A release that adds a
field on purpose can cause that.

Pass run B before you update or re-sign an old app with real workouts in it. If
iOS refuses an install, stop. Don't delete the app to get past the error.

- [ ] Run A passed. What happened:
- [ ] Run B passed. What happened:

#### 5.2 Update in the middle of a workout

**Setup.** The old build from 5.1, installed fresh, with `eight-weeks.json`.

1. Start a workout, log two sets and pause it.
2. Install the new build over the old one and open it.
3. Resume, log the rest and finish.

**Expect.** The workout is still paused with its two sets and the same active
time. Calendar gets one workout with every set.

- [ ] Passed. What happened:

#### 5.3 Move from the old app to version 1

**Setup.** With its new bundle ID, version 1 installs next to an old test build
and starts empty. Workouts move over with a backup. Install a build with the old
bundle ID fresh and restore `eight-weeks.json`. Log a workout with a note, set a
goal by hand, save a timer, log a weigh-in and choose another theme. Finish the
workout, because the app doesn't make a backup during one. Then move the old app
into a folder: both apps have the same name and icon.

1. In the old app tap Account → **Backups** → **Export to Files** and save the
   file as `old.json`. Copy it to a computer too.
2. Install version 1 and open both apps.
3. In version 1 restore `old.json` with **Include account records**. Do this
   before you sign in, log or change anything. A setting you change first is
   newer than the backup, so it would win.
4. Export a backup from version 1 as `new.json`. Compare it with `old.json` using
   the command in [5.1](#51-update-without-losing-anything).
5. Go through Workout, Progress, Calendar, Timers, body weight and the theme in
   both apps, side by side.
6. In version 1 log a workout and turn on rest alerts. iOS asks again, because
   it's a new app.
7. Only now delete the old app. Restart the phone and open version 1.
8. If the build has sign-in, sign in with a test account and look at it on the
   web.

**Expect.** Version 1 starts empty, and the old app still has everything. The
command prints `same`. Both apps show the same. Deleting the old app changes
nothing in version 1. After signing in, the account has every workout once.

- [ ] Passed. What happened:

People with an old build have to make this move with their real workouts. Don't
do that until this check has passed with the release build, and keep the backup
file afterwards. If the old app no longer opens because its signing ran out,
don't delete it. Install a build with the old bundle ID over it first, as in run
B of [5.1](#51-update-without-losing-anything), and then make the backup.

#### 5.4 One hundred sets with interruptions

**Setup.** Fresh install with `offline-100.json`. Airplane Mode on. Record the
screen: 5.5 uses the recording.

1. Start the workout and log 50 sets. Lock and unlock the phone a few times.
2. Force-quit after set 50, open the app and log the other 50.
3. Finish, then export a backup.

**Expect.** The count goes up by one each time and ends at "100 of 100 sets
logged". Calendar has one workout. Progress counts 100 sets.

- [ ] Passed. What happened:

#### 5.5 Time it

**Setup.** Add Screen Recording to Control Center and turn on Do Not Disturb.
Restore the file each step names, close all apps and wait a minute.
[Performance budgets](#performance-budgets) has the limits and says how to read
the times.

1. **Launch**, with `eight-weeks.json` and again with `one-year.json`:
   force-quit, wait ten seconds and tap the icon. Ten times.
2. Restart the phone and record the first launch after it.
3. **Open a workout**, with `one-year.json`: tap **Start workout**, then discard
   it. Ten times.
4. **Log a set**: use the recording of 5.4.
5. Time the first launch of a fresh install too.
6. Time one restore of `one-year.json` into a fresh install, from confirming it
   until the result shows. It has no budget yet.

**Expect.** Every median and worst time is within its budget.

| Check | Every time in ms | Median | Worst |
| --- | --- | ---: | ---: |
| Launch, eight weeks | | | |
| Launch, one year | | | |
| First launch after a restart | | | |
| First launch of a fresh install | | | |
| Open a workout | | | |
| Log a set | | | |
| Restore one year | | | |

- [ ] Passed. What happened:

#### 5.6 App size

**Setup.** A Release build, freshly installed.

1. In Settings → General → iPhone Storage → workout guy, write down App Size.
2. With `one-year.json` restored, write down Documents & Data too.
3. Write down the download size App Store Connect shows for the uploaded build.

**Expect.** The app size and download are within budget.

- [ ] Passed. What happened:

### Sitting 6: sign-in and sync

S1 to S5 in [transfer and sync](iphone-transfer-sync.md), for #120. Wait until
sign-in, goal conflicts, opening offline, Sign in with Apple, account deletion
and signed-in files are merged. Then use a Release build
whose [account settings](../../ios/docs/account-settings.md) name a disposable
Supabase project. Never use the real project here. The owner's short
[checks on test phones](../../ios/docs/auth-sync.md#checks-on-the-test-phones)
are the ones that do.

Set the project up with the release's [schema.sql](../../supabase/schema.sql).
After 6.1, when it has an account, run
[goal-times.sql](../../supabase/checks/goal-times.sql) in its SQL editor. No error
means that it keeps goals set by hand, which 6.9 needs.

Have two test email addresses, A and B, and the test web build of the same
project in a browser.

| Date | Phone | iOS version | Commit | Web commit |
| --- | --- | --- | --- | --- |
| | | | | |

#### 6.1 Email codes

**Setup.** Fresh install, online.

1. Tap Account → **Sign in**, enter address A and tap **Email me a code**.
   Finish the check if one appears.
2. Enter a wrong code, then the right one.
3. Sign out. Ask for two codes in a row and enter the first.
4. Enter a code you've already used, and one that has expired.

**Expect.** The code arrives. Wrong, old, used and expired codes are refused
with a clear message, and you can always ask for a new one. The right code signs
you in.

- [ ] Passed. What happened:

#### 6.2 Google and Apple

**Setup.** Signed out.

1. Tap **Continue with Google** and cancel. Then sign in with it.
2. Do the same with Sign in with Apple, once with your address and once with
   Hide My Email.

**Expect.** Cancelling returns to the sign-in sheet with nothing changed.
Signing in returns to the app. Write down which account each way opens.

- [ ] Passed. What happened:

#### 6.3 Workouts made before signing in

**Setup.** Fresh install, signed out. Do 1.2 and 1.3, save a timer, log a
weigh-in, and delete a second program.

1. Start a workout and try to sign in.
2. Finish it and sign in with address A.
3. Look at the same account on the web.

**Expect.** Step 1 says a workout is in progress. In step 2 the sheet says "Your
workouts move into this account". Afterwards everything is there once, on both
the phone and the web. The deleted program stays deleted.

- [ ] Passed. What happened:

#### 6.4 A first load on a bad connection

**Setup.** On the web restore `one-year.json` into account A and let it sync.
Fresh install on the phone.

1. Sign in. When it says "Loading your workouts", turn on Airplane Mode.
2. Open Account and go back to Workout. Force-quit and reopen.
3. Turn the connection back on.

**Expect.** You never see an empty or half-filled Workout tab. It keeps saying
that it's loading or waiting for a connection. Then the whole year appears.

- [ ] Passed. What happened:

#### 6.5 Changes on the phone and the web

**Setup.** Signed in as A on both.

1. Log a set on the phone and watch the web. Change a goal on the web and open
   the app on the phone.
2. Turn on Airplane Mode. On the phone log a workout, edit a note and delete an
   earlier workout. On the web skip a different day and rename the program.
3. Reconnect. Open both.
4. On the phone change your plates, unit and theme, save a timer and log a
   weigh-in. Look at the web. Then change each one on the web and look at the
   phone.
5. Export every set as CSV on both: Account on the phone, progress on the web.

**Expect.** Step 1 shows up within seconds. After steps 3 and 4 both show the same,
with nothing lost or doubled, and Account says "Synced". The two CSV files have
the same rows.

- [ ] Passed. What happened:

#### 6.6 Open the app with no connection

**Setup.** Signed in and synced.

1. Turn on Airplane Mode, restart the phone and open the app.
2. Log a workout, force-quit and reopen.
3. Reconnect.

**Expect.** The app opens on your workouts without a connection. The workout is
on the web once after reconnecting. While offline, a line at the top says that
changes are saved on the iPhone and will sync later.

- [ ] Passed. What happened:

#### 6.7 The session ends somewhere else

**Setup.** Signed in as A on the phone and the web. A phone only notices when it
next renews its sign-in, by default within an hour. Give the test project a
short access token lifetime, or wait that long after step 2.

1. Turn on Airplane Mode on the phone and log a set.
2. Sign out on the web. This ends the session on every device.
3. When the phone's sign-in is due for renewal, reconnect it and open the app.
4. Try to sign in with address B, then sign in with A.

**Expect.** The phone asks you to sign in again and keeps the set. B is refused,
and nothing of A's shows. After A signs in, the set reaches the web once.

- [ ] Passed. What happened:

#### 6.8 Sign out and switch accounts

**Setup.** Signed in as A, with a saved timer and a weigh-in.

1. Tap **Sign out** with everything synced. Sign in again.
2. In Airplane Mode log a set and tap **Sign out**. Choose **Keep signed in**.
3. Sign out again and choose **Sign out and discard**. Reconnect.
4. Sign in as B.

**Expect.** Signing out removes A's workouts from the phone, not from the account.
With unsent changes the app warns you first. Nothing of A's shows after step 3:
check Workout, Progress, Calendar, Timers, body weight, a new backup and the
picture in the app switcher.

- [ ] Passed. What happened:

#### 6.9 The same goal changed in two places

**Setup.** Signed in as A on both, synced, both clocks set automatically (#109,
#111). The goal someone chose last wins, see
[ADR 0012](../adr/0012-a-goal-set-by-hand-keeps-its-own-time.md).

1. Take both offline. Set a goal by hand for one set on the phone. A minute later
   set a different one for the same set on the web. Reconnect the web, then the
   phone.
2. Do the same with another set the other way around: on the web first, on the
   phone a minute later. Reconnect the phone, then the web.
3. Take the phone offline. On the web set a goal by hand for an exercise's first
   set next week. On the phone do this week's workout with that exercise and log
   its sets at the top of the rep range, so its weight goes up. Reconnect.
4. On the web log one set of another exercise and leave the rest open. When the
   phone shows it, export a backup there. Change the goal of the next set on the
   web. When the phone shows that too, restore the backup on the phone.
5. Sign out on the phone, restore the same backup and sign in as A. If Account
   shows **Review goals**, close it, force-quit, reopen and then choose.
6. On the web change that goal once more, and **Sides** for its exercise. On the
   phone sign out, restore the same backup and sign in as A. In **Review goals**
   tap **Keep both copies and sync**, cancel once, then do it.

**Expect.** Nothing asks you to choose in steps 1 to 4. Both show the web's goal
after step 1 and the phone's after step 2. In steps 3 and 4 the goal set on the
web stays. In step 5 the older goal never comes back by itself: the app keeps the
web's goal or lets you choose. Both show the same goals in the end, and logged
sets never change. After step 6 both have a second program that ends in "(device
copy" and today's date, with the phone's version. The web's version is still the
current one, and Calendar and Progress count the shared sets once.

- [ ] Passed. What happened:

#### 6.10 Files while signed in

**Setup.** Signed in as A (#119).

1. Export a backup, a program file and the CSV on the phone. Export the same on
   the web.
2. Restore the phone's backup on the web, and the web's on the phone.
3. In Airplane Mode log a set and export a backup on the phone. Restore that file
   on the web. Then reconnect the phone.
4. Sign in as B and try to restore A's backup.

**Expect.** In step 2 neither restore has anything new to add. In step 3 the app
says it can only save the space it's showing, and asks first. The web gets the
unsent set from the file, and still has it once after the phone reconnects. For B
the app makes clear whose data it is and where it would go before it changes
anything.

- [ ] Passed. What happened:

#### 6.11 Delete the account

**Setup.** Signed in as B on the phone and the web, with some training.

1. Tap Account → **Delete account**. Read what goes and what stays, then cancel.
2. Start again and confirm. Turn on Airplane Mode straight away, force-quit and
   reopen. Then reconnect.
3. Look at the web.
4. Sign in with address B again.

**Expect.** Cancelling changes nothing. If step 2 interrupts the deletion, the
workouts stay closed until the connection is back, and then the app finishes by
itself. Either way the phone ends up empty. The web can't open B's account any
more. Signing in again starts a new, empty account.

- [ ] Passed. What happened:

#### 6.12 Stay signed in

**Setup.** Signed in as A and synced, with the short access token lifetime from
6.7. You need two builds with the same bundle ID and team. Start with the older
one.

1. Leave the app open and lock the phone until the sign-in is due for renewal.
   Unlock it.
2. In Airplane Mode log a set and force-quit the app. Go back online without
   opening it, install the newer build over it and open that.
3. Delete the app while you're signed in. Install it again and open it.

**Expect.** After steps 1 and 2 you're still signed in, and the set reaches the
web once. After step 3 the app is empty and signed out. iOS can keep a saved
sign-in when an app is deleted, which only a real phone shows.

- [ ] Passed. What happened:

### Sitting 7: trainer and client

For #122. Uses the same build and project as sitting 6, with three test
accounts: a trainer and two clients. Run it once with the trainer on the iPhone
and a client on the web, and once the other way around. Two iPhones are better
if you have them.

| Date | Trainer's device | Client's device | iOS version | Commit |
| --- | --- | --- | --- | --- |
| | | | | |

#### 7.1 Invite and join

**Setup.** All three accounts are new.

1. Sign in as the trainer and choose **I'm a trainer**. Open Account → Trainers
   and clients and add a client. Tap **Share code**.
2. Sign in as the first client. Enter a wrong code, then the right one, and tap
   **Join**.
3. On the trainer's phone add the second client, tap **New code** and give them
   the old code first.

**Expect.** Wrong and replaced codes are refused. Each client joins once and sees
only their own programs and this trainer's. The trainer's card stops saying that
it's waiting for them.

- [ ] Passed. What happened:

#### 7.2 Assign a program three ways

**Setup.** The trainer has three programs.

1. Send one with **Make it current**, one with **Queue after current** and one
   with **Add without starting**.
2. Send a fourth and turn on Airplane Mode right after tapping **Send**.
   Reconnect and send it again.

**Expect.** The client has one current program, one next and one inactive. The
fourth arrives once.

- [ ] Passed. What happened:

#### 7.3 The client trains and the trainer watches

**Setup.** The first client has a current program.

1. The client turns on Airplane Mode, swaps an exercise for today, finishes the
   workout and does a one-off.
2. The client reconnects.
3. The trainer refreshes the client list and opens the client's space.

**Expect.** The trainer sees both workouts once, with the swap. The client can't
edit the trainer's program.

- [ ] Passed. What happened:

#### 7.4 Notes and replies

**Setup.** Carry on from 7.3.

1. The client writes a workout note.
2. The trainer opens that exercise and sends a reply.
3. The client opens the exercise.

**Expect.** The trainer can read the note but not change it. The reply shows under
the client's note.

- [ ] Passed. What happened:

#### 7.5 Check-ins and body weight

**Setup.** The client has both sharing switches off.

1. The client saves this week's check-in and a weigh-in. The trainer looks.
2. The client turns both switches on. The trainer looks.
3. While the trainer has them on screen, the client turns both off. The trainer
   refreshes, then force-quits and opens the app offline.

**Expect.** The trainer sees them only while the switches are on. Nothing is left
to see after step 3.

- [ ] Passed. What happened:

#### 7.6 Switch between spaces

**Setup.** On the web restore `one-year.json` into the trainer's own programs. The
trainer has two clients with different programs. Record the screen.

1. From the name at the top of the Workout tab, switch between My programs and
   the two clients ten times.
2. Try to switch during a workout, and in Airplane Mode with an unsent change.

**Expect.** Nothing from the last space shows, not even for one frame. Step 2 is
refused with a reason, and nothing is lost. Write down the ten times from tapping
the name to seeing that space's program.

- [ ] Passed. What happened:

#### 7.7 Removed while offline

**Setup.** The first client is in Airplane Mode in the trainer's space.

1. The client logs a set.
2. The trainer removes the client.
3. The client reconnects and opens the app.

**Expect.** The app says the space is no longer available. The trainer's program
leaves the phone and the client's own programs stay. The trainer never gets the
set.

- [ ] Passed. What happened:

#### 7.8 Leave, delete and report

**Setup.** The second client has an unsent change.

1. The client leaves the trainer.
2. The trainer deletes a client's space.
3. Report a problem from both accounts.

**Expect.** Unsent changes are sent or asked about before anything is removed. If
the connection drops halfway, trying again finishes it once. A report says what
it includes before you send it.

- [ ] Passed. What happened:

#### 7.9 What a file gives away

**Setup.** Body weight and check-in sharing off.

1. The client exports a backup, a program file and the CSV.
2. The trainer exports a backup while showing that client, and one while showing
   their own programs.
3. Search the files for the other person's email address, body weight, check-ins
   and invite code, and for "token".

**Expect.** None of those are in the files. The client's program file has their
training, notes and the trainer's replies.

- [ ] Passed. What happened:

### Sitting 8: go or no-go

For #123. Fill this in with the release build's results.

| Check | Evidence | OK? |
| --- | --- | --- |
| Sittings 1 to 7 passed, or every failure has an issue and an owner | | |
| No lost or doubled sets, nobody else's data, no failed restore, no unexplained difference | | |
| Every [budget](#performance-budgets) is met, or was changed on purpose | | |
| Every [difference from web](iphone-personal-coverage.md#differences-from-web) is approved or fixed | | |
| The app ran on the oldest supported phone with iOS 18 | | |
| Signing team and version are final, the bundle ID is `dev.integratedsoftware.workoutguy`, and 5.3 passed with that build | | |
| Everything [the live gate](../../ios/docs/auth-sync.md#the-live-gate) lists is done | | |
| The real Supabase project runs the release's [schema.sql](../../supabase/schema.sql), and [goal-times.sql](../../supabase/checks/goal-times.sql) gives no error there | | |
| The privacy policy, App Privacy answers and privacy manifest match what the app stores and sends | | |
| Someone can delete their account in the app, and the support address answers | | |
| Exercise demos, drawings and fonts may be used in an App Store app | | |
| It's written down how to stop a bad release: remove the app from sale, end the TestFlight build, and stop writes on the server | | |

**Decision:** go or no-go, the date, and who decided.

## Performance budgets

**The three median times were approved on January 1, 2027, for #116.** They
apply to the oldest supported phone with `one-year.json` restored. The worst
times and the sizes weren't put to the owner: they're our own working limits.

| What | Median | Worst | Samples | Today |
| --- | ---: | ---: | ---: | --- |
| Launch: from tapping the icon until **Start workout** shows | 1 s | 2 s | 10 | Never measured |
| Open a workout: from **Start workout** until **Log set** shows | 300 ms | 500 ms | 10 | Never measured |
| Log a set: from **Log set** until the next set shows | 100 ms | 250 ms | 100 | Never measured |

| Size | Limit | Today |
| --- | ---: | --- |
| App Size in iPhone Storage | 30 MB | Never measured. The bundled data is 5.6 MB, of which exercise demos are 4.6 MB |
| Download | 20 MB | Never measured |

Where the numbers come from:

- **Launch.** Apple aims for a
  [first frame within 400 ms](https://developer.apple.com/videos/play/wwdc2019/423/).
  This app then opens its database and reads your training, so the budget is
  1 second until you can start a workout.
- **Taps.** Apple says people
  [notice a delay over 100 ms](https://developer.apple.com/documentation/xcode/improving-app-responsiveness),
  and its tools report a hang from 250 ms. Logging a set happens most, so it
  gets the tightest budget.
- **Size.** The web app's shared demo files may grow to 12 MiB
  ([limit](../../src/domain/exerciseRig.test.ts)). The budget leaves room for
  that.

### Read the times from a recording

Nothing in the repository measures these yet, and simulator times say nothing
about a phone. A screen recording needs no code and works on the Release build.

1. Record as described in [5.5](#55-time-it), with one recording per check. It
   holds only test data, so an agent can count the frames with ffmpeg.
2. For each sample count from the first frame where the icon or button reacts to
   the first frame that shows the target. One frame at 60 per second is 17 ms.
3. Write down every time, then the median and the worst.

For logging, wait for the next set to appear, not for the button. The app ignores
**Log set** for half a second after each set, so a double tap can't log twice.

Force-quitting can leave parts of an app in memory. The first launch after a
restart is the slowest, and it has to meet the worst-case limit too.

For the download size, export the archive with App Thinning on and read
`App Thinning Size Report.txt`
([Apple's guide](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size)),
or look at the build in App Store Connect.

Restoring a year of training and switching spaces have no budget yet. Set one from
the first times in [5.5](#55-time-it) and [7.6](#76-switch-between-spaces).
Switching also depends on the connection.

If something misses its budget, open an issue with the times. Don't raise the
budget just to pass.
