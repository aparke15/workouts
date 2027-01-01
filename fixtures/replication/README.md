# Web replication transcripts for iPhone

These synthetic examples cover the desktop reference for [#120](https://github.com/aparke15/workouts/issues/120), [S1 and S2](../../docs/specs/iphone-transfer-sync.md#replication-acceptance-cases). They have their own version and commands, independent of the [v2 domain fixtures](../parity/README.md).

```sh
pnpm replication:check       # generate twice, compare committed bytes and replay each JSON file
pnpm replication:fixtures    # rewrite v1 after reviewing a behavior change
```

Both checks run under `pnpm test`. Recording requires committed web and schema sources. Each file names their last touching commit in `source`. Checks reuse that revision so unrelated commits leave the files unchanged. Each file carries the ordered kind lists for its registry. A new kind needs a typed sample in [cases.ts](../../scripts/replication/cases.ts).

Use the [v1 manifest](v1-manifest.json) for independent replay. Require every listed file, its exact step count and the same source revision. Before recording intentional changes, review and update the manifest against the scenario definitions and `git log -1 --format=%H -- src supabase/schema.sql`. With full Git history the generation check also verifies that the source is an ancestor that touched the reference files. Shallow clones and source archives still check the pinned revision and fixture bytes.

[Generation](../../scripts/replication/generate.test.ts) runs [replicate](../../src/sync/replicator.ts) with the web record sets, validators and dirty hooks in a fresh LiftDB on fake-indexeddb. The [test adapter](../../src/sync/testRemote.ts) calls the real SQL in disposable PGlite per [ADR 0001](../../docs/adr/0001-sync-tests-run-the-real-schema.md). Only the server clock is fixed and the revision sequence restarts for each isolated case. Accounts and spaces have synthetic aliases. Peer writes produce the recorded replies. No credentials, hosted service or private data are used.

## Cases

| File | Observable behavior |
| --- | --- |
| [registry](v1/registry.json) | Write all kinds in reverse order. Account pushes leave space edits pending. Each set pushes in registry order and advances its own cursor. Reordered nested timer keys produce no change. |
| [space-catch-up](v1/space-catch-up.json) | An older app misses days. After the upgrade, pull from zero, retain differing clean copies of known kinds, save the first page with a partial catch-up cursor, fail on the next request and resume. Known kinds beyond the old boundary apply normally. |
| [account-catch-up](v1/account-catch-up.json) | Array order matters on an ordinary pull. Backfill missing settings and preserve a known timer through the previous revision. |
| [account-clock](v1/account-clock.json) | SQL corrects an edit three hours ahead. A peer one millisecond later can win. |
| [in-flight](v1/in-flight.json) | Hold the push response. A new edit survives a stale winner and a same-millisecond edit survives an acknowledgement and equal-time pull. An unchanged slow-clock row takes the winner. A newer tombstone clears one pending edit and only the other retries. |
| [refused-siblings](v1/refused-siblings.json) | In a trainer's space a client's one-off day lands alongside two refused days. An equal-time trainer edit leaves the refusal in place. A newer copy clears one refusal. Editing the other day into an allowed one-off gets it accepted. |

## Goals set by hand

[goal-merge.json](goal-merge.json) has the cases for two versions of a set plan with goals set by hand (ADR 0012), written by hand rather than recorded. Each lists the fields that differ from `plan` in both versions and in what they merge to. The database, the web app and the iPhone app are each tested with every case in both orders.

[copied-goals.json](copied-goals.json) has the cases for which goal a program copy keeps when its source has several live plans for one set. The web app and the iPhone app each run them in both orders.

## Replay version 1

Use the [JSON-only replay test](../../scripts/replication/replay.test.ts) as a guide. Each file starts with **empty rows and settings**. Keep that database across steps, even after an offline error. All IDs and epoch milliseconds are explicit. `serverTime` records the fixed UTC clock in milliseconds. Replay needs no clock or ID generator.

1. Apply `writes` in order as whole-row puts. Ordinary writes mark the row dirty. A write with `clean: true` seeds a clean local version without marking it dirty.
2. Run one replication pass for `set` using its ordered registry, excluding `omitKind` for that step if present. Honor `pullOnly`. Suppress automatic retries and follow-up regeneration.
3. Consume `exchanges` in order. Check each outgoing `request` before supplying its reply. Push requests specify the RPC and rows. Pull requests specify the table, exclusive revision, requested limit and kinds. Space requests are bound to `space`, account requests to `account`. These are logical Remote calls. The transcript omits HTTP headers, credentials and SDK details.
4. While the request is pending, apply any `beforeReply` writes as in step 1. Then return `response` or fail the request for `"offline"`. A refused push row has the adapter's normalized revision 0. A short pull page can have a successor. Web prefetches that successor before committing the previous page.
5. Wait for the pass to settle and require every exchange to have been consumed. Compare `expected.result` including ordered changes and per-pass counts, or the offline error. Compare **all** stored rows including tombstones by kind and ID, with `dirty` separate from the payload. Compare decoded `settings` including revision, kinds, optional catch-up state and outstanding refusals. A pass can report zero new refusals while previous ones remain listed. Absent settings must be absent.

Compare decoded JSON values with exact integers, preserving array order and missing fields. The generator preserves object key order so that local and server objects can arrive in different orders. Ignore object key order when comparing. Report the case, step label, exchange or row key and expected versus actual differences on failure.

## Remaining checks

This slice tests a single replicator with a scripted transport. Native replay, real auth and HTTP, mixed-device convergence and interruption during a transaction remain unverified.

- **S3** still needs first-load staging, visibility and write locks, termination and restart, shared one-off IDs and atomic merge with regeneration.
- **S4** still needs suspended work across lifecycle changes and two-tab races (#104 and #107). Keep affected restore flows gated. Goals set by hand merge by their own time (#109, #111, [ADR 0012](../../docs/adr/0012-a-goal-set-by-hand-keeps-its-own-time.md)).
- **S5** still needs sign-in, cancellation, secure session storage, expiry, offline restart, sign-out, authorization and revocation checks with disposable identities in isolated Supabase. Follow the [verification protocol](../../docs/specs/iphone-plan.md#verification-protocol).
