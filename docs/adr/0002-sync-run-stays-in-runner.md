# The sync run stays in runner.ts, tested end to end

An architecture review proposed splitting `src/sync/runner.ts` into a sync scheduler (debounce, rounds, one run at a time) that takes a clock, the Remote and the space lifecycle, plus a thin command facade. We decided against it. The scheduler (`syncNow`'s queue-one-more and the triggers in `startSync`) is about 15 lines that haven't changed since sync first shipped, so it would hide almost nothing behind its interface. A fake-clock test would pin behaviour nobody changes. The part that does change, the sync run itself (`run()`), grows by one branch per feature and has had no bugs that e2e missed. It mostly orchestrates modules that are already deep and unit-tested (the replicator, the space lifecycle), and e2e drives it against the real schema (`e2e/fake-supabase.ts`).

## Considered options

- **Sync scheduler module with a fake clock**: rejected. It fails the deletion test.
- **`syncPass(deps)` tested against PGlite**: deferred. Revisit when `run()` gains a branch e2e can't reach cheaply (an error-recovery path, say), or after a bug in the run that e2e missed.
- **Moving `useSyncStatus`/`useCanEdit` out of `src/sync/status.ts` into `src/ui/`**: not worth its own change. It would remove React from `src/sync` but makes nothing more testable. It can ride along with a PR that touches those screens.
