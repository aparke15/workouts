# App Review

Accounts are optional on the iPhone. A reviewer can plan, log and look back at training without signing in, and needs the demo accounts only for sync and coaching.

Apple still needs [an active demo account](https://developer.apple.com/app-store/review/guidelines/#2.1) for the parts behind sign-in. This one needs two, a trainer and a client. The review notes and the user name and password go in [App Review Information](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/).

## How the reviewer signs in

People sign in with a code sent by email, which a reviewer can't receive. So the sign-in sheet has a **Use a password** link, and the server keeps a password only for the accounts listed in `password_accounts`. Nobody can sign up with one or set one in the app.

- The link is visible to everyone, because Apple doesn't allow hidden features.
- The bot check (CAPTCHA) runs before every try, so the reviewer sees it too.
- The passwords go only into App Store Connect. The accounts hold only made-up data, so a leaked password exposes nothing personal.

A reviewer will probably test **Delete account**. That's why there is a spare pair.

<details>
<summary>What else was considered</summary>

- **A shared mailbox** needs no code. But mail providers question sign-ins from new places, codes expire, and the mailbox password gets shared.
- **A built-in demo mode** works without a server. But Apple accepts one only with approval in advance, when legal or security duties rule out an account.

</details>

## Set up the demo accounts

You need four email addresses that reach your mailbox: a trainer, a client and a spare of each. The reviewer sees them. With many providers `name+trainer@…` reaches `name@…`.

First run the current [`supabase/schema.sql`](../../supabase/schema.sql) in the SQL editor. It has the list of accounts that may keep a password.

1. **Get two codes.** Open the website in a private window. Enter the trainer's address and choose **email me a code**. Don't enter the code there. Choose **use a different email** and do the same for the client. This also makes the accounts.
2. **Fill the pair** before the codes expire. The key is the public one.

   ```sh
   export DEMO_SUPABASE_URL=… DEMO_SUPABASE_KEY=…
   export DEMO_TRAINER_EMAIL=… DEMO_TRAINER_CODE=…
   export DEMO_CLIENT_EMAIL=…  DEMO_CLIENT_CODE=…
   node scripts/app-store/fill-demo.ts --remote
   ```

3. **Do both steps again** for the spare pair.
4. **Make the passwords.** Paste [`passwords.sql`](../../scripts/app-store/passwords.sql) into the SQL editor, put in the four addresses and run it. The editor may ask you to confirm, because the script ends old sessions. It shows the four passwords once.
5. **Copy them into App Store Connect.** The trainer goes in the user name and password fields, the others in the notes below. Don't save the query with your addresses in it.
6. **Sign in on an iPhone** with **Use a password** once for the trainer and once for the client.

**Before each submission** do steps 1 and 2 again for both pairs. That moves the dates up to today and undoes what a reviewer changed.

**After each review** do step 4 again. The old passwords stop working. A phone that is still signed in locks within an hour. If a reviewer deleted an account, repeat everything for that pair.

What the scripts do:

- [`fill-demo.ts`](../../scripts/app-store/fill-demo.ts) adds a trainer with four clients, about three months of training, notes, check-ins and body weight. All of it is invented. It uses the same calls as the app, so the server's rules apply. It stops if an account holds anything it didn't write.
- `passwords.sql` stops, and changes nothing, unless all four accounts were filled. So a typing mistake can't give somebody else's account a password.
- Codes work here because the server runs the bot check when a code is sent, not when it's entered. The dashboard can't do step 4: it sets a password only while creating a user, before the account can be on the list.

[`pnpm ios:supabase`](../../ios/docs/isolated-supabase.md) does steps 1 to 4 with these same files on a local Supabase with the bot check on, then signs in from the iPhone's code. Nobody has done them on the real project yet.

To try only the filling, use [the local test server](../../e2e/fake-supabase.ts). Its password for every address that starts with `demo-` is `demo-password`.

```sh
node e2e/fake-supabase.ts &
DEMO_SUPABASE_URL=http://localhost:54321 DEMO_SUPABASE_KEY=local \
  DEMO_TRAINER_EMAIL=demo-trainer@example.test DEMO_TRAINER_PASSWORD=demo-password \
  DEMO_CLIENT_EMAIL=demo-client@example.test DEMO_CLIENT_PASSWORD=demo-password \
  node scripts/app-store/fill-demo.ts
```

## Notes for the reviewer

Put the trainer in the user name and password fields. Fill in the client below, and only in App Store Connect. The limit is 4000 bytes. Check each step against the final build, since leaving a trainer and deleting a client's space in the app need [the last part of `schema.sql`](../../ios/docs/auth-sync.md#before-the-app-store) in production. Remove any line that isn't true.

```text
This app is a strength training log. It works for one person, or for a trainer and their clients. It is free, with no purchases and no ads.

WITHOUT SIGNING IN
No account is needed for most of the app. Open it, tap "New Program" or "New Workout", pick a template and log a set. Programs, timers, exercise guides, progress and the calendar all work this way. An account adds only two things: sync with the web app, and coaching between a trainer and a client.

SIGNING IN (FOR SYNC AND COACHING)
People normally sign in with a code sent by email. For review, tap Account, Sign in, then "Use a password", and use the trainer account in the sign-in fields above. A short check that you are a person comes first. All names and training in the demo accounts are made up.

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
- "Search for a demo" opens the browser or the YouTube app.
- The app gives general fitness information. It is not a medical device.
```

Also needed there: a contact name, email and phone number with country code, for Apple only.
