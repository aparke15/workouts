# iPhone transfer and sync contract

Contract for #119, #120 and #122. Accounts are optional on the iPhone. Without one, workouts are stored on this iPhone, and signing in moves them into the account and syncs them. Reference revision b8ae2e6. Run each destructive case with disposable accounts and synthetic records.

## Move a history

1. On web, finish or discard the workout in progress. Explain that the live stopwatch stays on this device. Show pending and refused counts. Preserve a dated backup before switching writers. Keep the browser installation until recovery is verified.
2. For cloud history, sign in afresh on iPhone and finish first load. Compare programs, finished workouts, goals and latest sets by space. If local changes are missing, preview a backup against the correct shown space. Never promise that signing in transfers unsent edits.
3. Without an account, export a phone backup and open it through Files offline. Show source, date, included spaces, account selection, destination and counts. A phone backup may contain only the shown space. A server snapshot overlays eligible pending and refused edits. Warn that files contain personal data.
4. Recheck destination, membership and local revision on confirmation. Recompute preview on change. Merge once and report added, updated, deleted, same, kept-newer, disallowed and invalid rows. Cancel or failure leaves the original usable. Export again and verify in a fresh web profile before removing any source.

## File acceptance cases

Use src/domain/backup.ts, src/db/backup.ts, src/sync/backup.ts and src/domain/programImport.ts as executable references.

- B1. For liftlog-backup v1 preserve IDs, millisecond timestamps, account rows and tombstones. Compare by kind and ID, ignoring export time and object key order. Exclude sync metadata. A newer local row wins, ties stay local, newer incoming deletions apply. Repeat import must add nothing. Compare regenerated plans separately with the reference.
- B2. Reject wrong format or version. Show parser skips and limits before accepting valid rows. Test truncated JSON, oversized fields, invalid references, cancellation and disk full. Never silently discard an unknown kind.
- B3. Apply restoreTarget and clientMayPush. A synced client restores only to its corresponding shown space, with training and allowed one-off structure. Exclude trainer plans. Test a different trainer, personal-to-personal transfer and no shown space. Confirm the intended owner explicitly because a portable file cannot authenticate its creator.
- B4. A liftlog v1 program export creates an independent copy. Remap references and deterministic slot IDs. Verify archived logs and exclusions against EXPORTED_KINDS and NOT_EXPORTED. Never treat a program file as a backup.

## Replication acceptance cases

The [desktop S1–S2 transcripts](../../fixtures/replication/README.md) capture synthetic web requests, replies and committed state for offline native replay.

- S1. Reproduce src/sync/replicator.ts for each record set. Push in registry order through push_records or push_account_records. Persist revision and known kinds with each applied page. Add a new kind and replay from zero for missing kinds without overwriting known ones. Compare server winners and refused counts.
- S2. Pause a push, edit locally, then deliver its old response. Preserve the newer edit. Replay equal timestamps, skewed clocks and nested JSON with reordered keys. A dirty or refused edit survives a pull at equal time. A strictly newer remote replaces it. A refused row stops retrying until edited while valid siblings land.
- S3. Kill after each first-load page and immediately before final commit. Without local programs, hide and lock incoming rows. With local programs, stage arrivals and permit only eligible local or newly made programs. Resume from durable cursor. Merge, regenerate and clear loading together before push. Reproduce half-pulled-edit.test.ts and the shared one-off ID case.
- S4. Suspend each network step then switch, leave, restore, delete or change account. Resume the old operation. Assert no wrong-space payload at the transport, no stale local commit and no previous account visible. Check web with two tabs (#104, #107). Exercise #109 and #111 with an older restored plan and a newer manual goal. The goal someone chose last wins on both clients ([ADR 0012](../adr/0012-a-goal-set-by-hand-keeps-its-own-time.md)).
- S5. Test email code, configured CAPTCHA, Google callback cancellation and replay, expired credentials, offline restart and pending sign-out. Store sessions in Keychain. Never log tokens, notes or body entries. Verify denied writes directly against SQL and revocation with two real test identities. Disable sharing and confirm subsequent trainer reads exclude the data.

For each case save redacted event order, expected and actual row differences, cursors and retry outcome. PGlite validates schema rules. An isolated Supabase environment must also exercise auth, transport and web/iPhone convergence.

The [local Supabase results](../../ios/docs/isolated-supabase.md#recorded-results) document the subset exercised with Chromium, native Swift, Auth and PostgREST on one disposable database. The remaining checks are on [test phones](../../ios/docs/auth-sync.md#checks-on-the-test-phones).
