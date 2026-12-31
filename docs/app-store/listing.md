# Listing text

`pnpm test scripts/app-store/listing.test.ts` checks every count and limit here. Limits: [app information](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information/), [version information](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/).

## App record

| Field | Value |
| --- | --- |
| Platform | iOS |
| Bundle ID | `dev.integratedsoftware.workoutguy` |
| Oldest supported version | iOS 18 (from the build, not typed in) |
| Primary language | English (U.S.) |

The bundle ID can't change after the first build is uploaded. It isn't shown to people, so it also works if the app gets another name. The project gets this ID from `feat/privacy-and-support`.

## Name

11 of 30 characters

```text
Workout Guy
```

**Not final.** The name is chosen with the owner, outside this repository. Apple's rules: [2.3.7](https://developer.apple.com/app-store/review/guidelines/#2.3.7) and [5.2.1](https://developer.apple.com/app-store/review/guidelines/#5.2.1). App Store Connect says whether a name is free only when the app record is created.

The rest of the listing never uses the name. A new one also has to change in the app, the website, the policy and the sign-in emails.

## Subtitle

28 of 30 characters

```text
Strength programs & coaching
```

## Promotional text

138 of 170 characters. This can change without a review.

```text
Plan your training week by week, log every set, and see your progress. Train on your own or with a trainer, on your iPhone and on the web.
```

## Description

1822 of 4000 characters

```text
Plan your strength training, log it set by set, and know what to lift next. Work on your own, or connect with a trainer who builds your program and sees how it goes.

No account needed. Plan and log your training without signing in. Add a free account when you want sync or coaching.

PROGRAMS THAT PROGRESS
• Start from 14 ready-made programs or 22 single workouts, or build your own
• Every set has a goal. When you reach the top of your rep range, the next goal goes up
• Supersets, drop sets, AMRAP sets and sets to failure
• Skip a day, swap an exercise or change the plan partway through

QUICK TO LOG
• Your goal is filled in, so a set often takes one tap
• Rest timer with an optional alert
• Warm-up sets, and which plates to load on the bar
• Tabata, EMOM and AMRAP timers

LEARN THE MOVEMENTS
• 807 exercises, each with written steps and a 3D demo
• Turn the demo to see it from the front or the side

SEE YOUR PROGRESS
• Weekly workouts, sets and training time
• A map of the muscles you trained
• Charts and records for every exercise
• A training calendar
• Body weight and body fat, if you want to log them

FOR TRAINERS AND CLIENTS (WITH AN ACCOUNT)
• Trainers invite clients with a code and assign them programs
• Clients log their sets, and the trainer sees them
• Clients leave notes on an exercise, and the trainer replies
• Short weekly check-ins on sleep, soreness and energy
• Clients choose whether to share check-ins and body weight. Both are off to begin with

YOUR DATA
• With an account, sync between your iPhone and the web app
• Keep logging without a connection
• Bring in a program from an Excel file, and export your sets as a spreadsheet
• No ads and no tracking

This app gives general fitness information, not medical advice. Check with a doctor before you start a new training program.
```

## Keywords

94 of 100 bytes. Apple also searches the name, subtitle, company and category, so none of those words are repeated.

```text
gym,lifting,tracker,log,trainer,client,exercise,muscle,sets,reps,weight,planner,superset,timer
```

## Categories

- Primary: **Health & Fitness**. Apple's [description](https://developer.apple.com/app-store/categories/) names workout tracking.
- Secondary: none. No other category fits.

## Copyright

29 characters. Apple adds the © itself.

```text
2026 Integrated Software, LLC
```

## Addresses

| Field | Value |
| --- | --- |
| Support URL | `https://workout-guy.pages.dev/support.html` |
| Privacy Policy URL | `https://workout-guy.pages.dev/privacy.html` |
| Marketing URL (optional) | leave empty |

"What's New" isn't asked for on a first version.
