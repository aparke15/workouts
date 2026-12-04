# Sync tests run the real schema in PGlite, not an in-memory fake

Sync unit tests talk to the server through an adapter that runs the real `supabase/schema.sql` in PGlite, in the same process. There is no in-memory fake of the server. We had three: `FakeRemote`, the account-records fake in `account.test.ts`, and the SQL itself. They had drifted into three different tie-break rules, and the fakes skipped the server's limits (rows per push, record size, future-dated changes), so the replicator's tests were checking rules the server doesn't use. PGlite starts in about a second per test file, which is cheap enough to give up the speed of a fake.

## Consequences

- Tests that need a row the server would refuse write it straight into `records` as the database owner. That write is for setting up a test, not part of the `Remote` seam.
- When two edits have the same timestamp, the server picks the winner by `md5(data)`. Tests assert that phones end up agreeing, not which copy wins.
