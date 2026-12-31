# Shared exercise library: removing an exercise and blocking a sender

For the owner of the Supabase project. Run the SQL in the project's **SQL
editor**. Replace the words in capitals and keep the quotes.

Nothing in the app shows who suggested an exercise, not even to library admins.
Only these queries do. Don't pass on what they show.

## 1. Withdraw the exercise

A report email names the exercise and its library id. In the web app, as a
library admin: **account → withdraw an exercise**, search for the name or paste
the id, then **withdraw**. The iPhone app has no review screen.
A suggestion that is still waiting is under **review suggestions → reject**.

## 2. Find who sent it

```sql find
select l.id, l.name, l.status, l.created_at, l.created_by as account_id, u.email
from public.library_exercises l
left join auth.users u on u.id = l.created_by
where l.key = public.library_key('EXERCISE NAME') or l.id::text = 'LIBRARY ID'
order by l.created_at;
```

Several people can suggest the same name. The sender is the row with the id from
the report. An admin may have changed its text before approving it. An empty
`account_id` means that account was deleted, and the sender can't be found.

## 3. Block the login

```sql block
with ended as (delete from auth.sessions where user_id = 'ACCOUNT ID')
update auth.users set banned_until = now() + interval '100 years'
where id = 'ACCOUNT ID' returning email, banned_until;
```

Don't delete the account instead. That unlinks its approved exercises, so step 4
can't find them, and the same address can sign up again.

## 4. Reject everything else it sent

Look first:

```sql list
select id, name, status, created_at, howto from public.library_exercises
where created_by = 'ACCOUNT ID' and status <> 'rejected' order by created_at;
```

Then reject all of it, approved and waiting:

```sql reject
update public.library_exercises set status = 'rejected', reviewed_at = now()
where created_by = 'ACCOUNT ID' and status <> 'rejected' returning id, name;
```

**Run step 4 again an hour later.** Until its access token runs out, the blocked
account can still send suggestions. Nobody else sees them, because they wait for
review, but they do fill the queue.

To unblock:

```sql unblock
update auth.users set banned_until = null where id = 'ACCOUNT ID';
```

## What a blocked person can still do

Tried on 2026-12-31 with synthetic accounts on a local Supabase stack
([setup](../ios/docs/isolated-supabase.md), CLI 3.8.0), running the queries above.

| After step 3 | Result |
| --- | --- |
| Get a new access token | Refused at once, and so is every later sign-in, by email code or Google |
| Ask for an email code | The email still arrives. Entering the code is refused: "User is banned" |
| Use the access token they already have | Works until it runs out, at most an hour (Supabase's default, 3600 seconds). They can read the shared library and their own programs, sync changes and send suggestions |
| Read what is already on their phone | We can't remove it |
| Make a new account with another email address | Not prevented |

Google sign-in wasn't tried locally. It belongs to the same account, so the same
block applies. If **Authentication → Sessions** or the JWT settings in the project
use a longer access token, wait that long instead of an hour.

Once the token runs out, the web app is signed out and the iPhone app asks them to
sign in again. This is from the code and wasn't tried with a blocked account.

## What withdrawing does to people who use the exercise

An app replaces its copy of the library at a sync, at most once an hour. An
offline phone keeps the old copy until it syncs again. After that:

- It is gone from search and swap suggestions, and so are its how-to and muscles.
- Exercises already in programs keep their name and settings, and every logged set
  stays, because programs store only the name.
- Its sets no longer count toward muscles, for past weeks too. They are listed as
  not counted.
- Anyone can suggest the name again. It then waits for review like any other.

An exercise withdrawn by mistake can be approved again in the SQL editor:

```sql restore
update public.library_exercises set status = 'approved', reviewed_at = now()
where id = 'LIBRARY ID' returning name;
```
