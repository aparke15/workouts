# The iPhone opens a signed-in space offline

After a relaunch the iPhone app kept an account's workouts closed until the server had confirmed the session and the membership. Someone in a gym with no signal couldn't log a set. Web has always opened what's on the phone first and synced after (`src/sync/runner.ts`). Now the iPhone app does the same.

- **It opens before any request.** `AccountService.start` never waits for the network, online or not. A slow connection, or Wi-Fi with a login page, looks to the phone like a working one, so asking first would leave the person at a spinner.
- **Only the last shown space opens,** and only if all of this holds: the Keychain session is readable and names the same sign-in and owner as the database, the server has confirmed this account's membership of this exact space on this phone, the space's first load has finished, and no refusal, sign-out, departure or removal is recorded. Anything else stays closed.
- **Opening is not permission to send.** The stored access token counts as expired whatever its date, because the server accepts an unexpired token even after a sign-out elsewhere. The first request therefore renews the session. Every sync then reads the membership list before it moves a record. The grant is pinned to one account and space, so nothing can go to another.
- **The role is remembered.** A client can't change a trainer's program offline either. The last membership row (role, name, trainer's email, number of members) is kept with the session in SQLite, as web keeps its shown space. It is cleared when the space changes and goes with the session at sign-out.
- **When the server refuses,** the space closes as before. A refused session keeps unsent changes for the same owner. A lost space is removed with its unsent changes, and the app says so.

## No time limit offline

A phone never has to check in. Web has no limit, and the reasons hold here too. The workouts are already on the phone, so a limit protects little: it would only hide them from the person who logged them, on the trip or in the basement gym where they need them. A limit would also trust the phone's clock, which anyone can change. What matters is that nothing is sent or fetched for someone who lost access, and that is checked on every connection.

The cost is that a client removed from a space, or someone signed out elsewhere, can still read what was already on the phone until it next connects.

## Consequences

- A phone whose session was ended elsewhere shows its workouts briefly at launch, until the server answers. Web does too.
- An unfinished first load stays closed offline, including programs brought into the account from this phone while they wait for it or for a goal review. This is stricter than web, which keeps those usable.
- If the phone can't record a refusal or removal anywhere (neither SQLite nor the Keychain for a refusal, or SQLite for a removal) and the app is then closed, the space can open again offline. The next connection repeats the refusal before anything is sent.
- A database from before this change needs one connection before it opens offline.
