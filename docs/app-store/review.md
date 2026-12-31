# App Review

Accounts are optional on the iPhone. A reviewer can plan, log and look back at training without signing in, and needs the demo accounts only for sync and coaching.

Apple still needs [an active demo account](https://developer.apple.com/app-store/review/guidelines/#2.1) for the parts behind sign-in. This one needs two, a trainer and a client. The review notes and the user name and password go in [App Review Information](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/).

## How the reviewer signs in

People sign in with a code sent by email, which a reviewer can't receive.

| Option | For | Against |
| --- | --- | --- |
| Shared mailbox | No code | Mail providers block or question sign-ins from new places. Codes expire. The mailbox password gets shared, and it can be used to change the account |
| **Password for the demo accounts only** | Fits App Store Connect's user name and password fields. Uses the real sign-in and sync, so the reviewer sees the real app | A small change to the sign-in sheet |
| Built-in demo mode | Works without a server | Apple accepts one only with approval in advance, when legal or security duties rule out an account. It also needs a fake server in the Release app |

**Recommendation: the password.** Nothing is built yet. It would work like this:

1. The Supabase project creates the two accounts, plus a spare pair, each with a long random password. Nobody else has a password, so the password route opens no other account.
2. The iPhone sign-in sheet gets a small **Use a password** link. It must be visible, because Apple doesn't allow hidden features.
3. The server accepts passwords only for existing accounts, so nobody can sign up with one.
4. The passwords go only into App Store Connect. Change them after each review.
5. The accounts hold only made-up data, so a leaked password exposes nothing personal.

Check first whether the bot check (CAPTCHA) on sign-in also covers passwords. If so, it must work for the reviewer too.

A reviewer will probably test **Delete account**. That's why there is a spare pair.

## Fill the demo accounts

[`fill-demo.ts`](../../scripts/app-store/fill-demo.ts) adds a trainer with four clients, about three months of training, notes, check-ins and body weight. All of it is invented. It uses the same calls as the app, so the server's rules apply.

```sh
export DEMO_SUPABASE_URL=… DEMO_SUPABASE_KEY=…      # the public key
export DEMO_TRAINER_EMAIL=… DEMO_TRAINER_PASSWORD=…
export DEMO_CLIENT_EMAIL=…  DEMO_CLIENT_PASSWORD=…
node scripts/app-store/fill-demo.ts --remote
```

- It stops if an account holds anything it didn't write.
- Run it again just before each submission. It moves the dates up to today and undoes what a reviewer changed.
- If the bot check blocks the password, pass `DEMO_TRAINER_TOKEN` and `DEMO_CLIENT_TOKEN` from a signed-in session instead.

It has only been run against [the local test server](../../e2e/fake-supabase.ts), never a real project. That server has no passwords, so the password route itself is untested. To try it locally:

```sh
node e2e/fake-supabase.ts &
DEMO_SUPABASE_URL=http://localhost:54321 DEMO_SUPABASE_KEY=local DEMO_CODE=123456 \
  DEMO_TRAINER_EMAIL=trainer@example.test DEMO_CLIENT_EMAIL=client@example.test \
  node scripts/app-store/fill-demo.ts
```

## Notes for the reviewer

Put the trainer in the user name and password fields. Fill in the client below, and only in App Store Connect. The limit is 4000 bytes. Check each step against the final build, since parts of it describe work that isn't merged or built yet: the password sign-in, account deletion, and [some of the reporting and blocking](answers.md#user-generated-content-rules). Remove any line that isn't true.

```text
This app is a strength training log. It works for one person, or for a trainer and their clients. It is free, with no purchases and no ads.

WITHOUT SIGNING IN
No account is needed for most of the app. Open it, tap "New Program" or "New Workout", pick a template and log a set. Programs, timers, exercise guides, progress and the calendar all work this way. An account adds only two things: sync with the web app, and coaching between a trainer and a client.

SIGNING IN (FOR SYNC AND COACHING)
People normally sign in with a code sent by email. For review, tap Account, Sign in, then "Use a password", and use the trainer account in the sign-in fields above. All names and training in the demo accounts are made up.

Second account, a client of that trainer:
Email: [client email]
Password: [client password]

WHAT TO TRY WITH THE DEMO ACCOUNTS
1. As the trainer, open Account, then "Trainers and clients". You see four clients. Sam and Jordan have notes to answer.
2. Sign out and sign in as the client, Sam. The Workout tab shows the program from the trainer. Tap "Start workout" and log a set.
3. While logging, open the exercise guide for written steps and a 3D demo.
4. Progress shows weekly totals, trained muscles, exercise charts and body weight.
5. Sign back in as the trainer to see the new set.

ACCOUNT DELETION
Account, then "Delete account". This removes the account and its data at once. If you delete a demo account, a spare is:
Trainer: [spare email] / [spare password]
Client: [spare email] / [spare password]

OTHER NOTES
- Notifications are optional and only announce the end of a rest.
- User-generated content (guideline 1.2). Two kinds exist:
  1. Shared exercise library. A signed-in person can suggest an exercise (a name, how it is logged, optional written steps; no pictures or links). One of us reviews every suggestion, and nobody else sees it until it is approved.
  2. Notes between a trainer and their own client. They connect only with a code the trainer gives the client. There is no search for people, public posting, feed or open messaging.
- Reporting: "Report a problem", on shared exercises and by the coaching notes, emails support@integratedsoftware.dev. We answer reports and remove content that breaks our rules.
- Blocking: a client can leave a trainer, and a trainer can delete a client's space, in Account, "Trainers and clients". After that neither can write to the other. We can also close the account of someone who sends abusive suggestions.
- Contact details are in Account and on the support page.
- "Search for a demo" opens a web search in the browser.
- The app gives general fitness information. It is not a medical device.
```

Also needed there: a contact name, email and phone number with country code, for Apple only.
