# Manual goal conflict experiment for #111

This is an isolated test of the December 26 decision. Only
[`offline-goal.test.ts`](../offline-goal.test.ts) imports the experiment.
It uses fake IndexedDB and the repository's SQL in a new in-memory PGlite.
Leave the deployed schema and both apps unchanged.

Run `pnpm exec vitest run src/sync/offline-goal.test.ts --reporter=verbose`.
The original failing control on `39c0d4f` has a 60 lb override on week four.
Phone B edits it to 80 lb or clears it. Phone A earns a progression offline
and changes the generated weight from 45 to 50 lb. A later row timestamp
previously put the stale 60 lb back on all three replicas.

## Decision

* Keep the existing generated row winner. Merge a manual choice only
  between the same live slots, including their creation time.
* A manual set, clear, scoped clear or Undo has its own `overrideAt`.
  A positive time with no override means an intentional clear. Zero
  identifies a newly generated slot with no prior manual choice. An absent
  field means the edit time is unknown. Import, regeneration and logging
  cannot manufacture that evidence.
* Compare reliable times independently of `updatedAt`. When values differ
  and a time is unknown or tied, keep both. A failed push rolls back and
  a failed pull leaves its cursor before the page. Reopening the database
  can reconstruct the comparison. Confirming one side rechecks the local
  value, account, space generation and server revision. The extra revision
  check protects against a second edit during the review.
* An offline writer must upgrade. The test setup checks both client
  versions before it installs the experimental RPC. The RPC independently
  refuses the old signature, and authenticated clients cannot invoke the
  previous implementation by name.

## What this proves and what remains

The tests exercise ordinary replication, plan-only propagation, earned goals,
shared programs, deleted and replaced slots, stale replies, ties, explicit
clears, Undo and a clock ahead of the server. A legacy backup uses the real
file importer. Its first load stops with both versions in separate stores
and zero uploads, including an interruption during discovery or staging.
An ordinary review cannot finish that load.

For a single untrained set in a personal program, [the first-load
experiment](first-load.ts) offers a fresh comparison after a restart.
Choosing the device or server value checks the account, space generation,
program structure, training and latest server page again. The saved choice
can also be a deliberate clear. Settlement merges and regenerates in one
local transaction. Until the service accepts the choice for that exact
revision, the device holds its original value and the service holds its
own. A failed transaction preserves the first-load comparison. A lost
connection after that transaction leaves the ordinary review available.
The three replicas must agree on both the chosen value and the earned
progression, with three logged sets and no pending writes.

On web revision `de8e106` (#250), the first-load tests let `syncSpace`
record the local programs and interrupt its first page. They check that
the loading state survived, staging is empty and nothing went to the
server. The next pull stages the two versions for review. This setup
uses the same first-load transaction as the app.

The experiment deliberately stops for changed structure, multiple choices,
trained weeks, refused records, a live session or a shared space. These need
the complete review and the existing option to keep a separate program.
The local receipt compares full synthetic rows for test purposes. A real
implementation would bind a compact revision to the signed-in owner.

This is not a rollout mechanism. The capability input is simulated. A real
cutover needs compatible web and iPhone writers, including every creation,
copy, restore, assignment and Undo path. Check old queued edits and reject
unsupported writers server-side. Keep trained-week, structure, role, unit,
per-side and active-session restrictions in the existing review. Integrate
the experiment with the full review and replay it with web and Swift peers
before enabling it.
The prototype handles one ordinary review at a time. Retry of a refused
record, recovery after a partially applied multi-page pull and full owner
identity binding need mixed-client checks. Use a typed, private response
for conflict data before rollout. The SQL exception detail here is for
synthetic fixtures only and must never contain a real person's training.
