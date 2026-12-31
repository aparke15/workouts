# S4 desktop web evidence for #120

At 02ad5a9, all five isolation checks fail in Chromium. They pass since the fix, described first. See [#104](https://github.com/aparke15/workouts/issues/104), [#107](https://github.com/aparke15/workouts/issues/107) and the [transfer contract](iphone-transfer-sync.md).

## Verification after the fix

The first five failing cases now pass, alongside both controls. Additional tests switch away and back to B before releasing an old page, and release a held push winner after another tab forgets B and creates an identical pending edit in A. The old response must leave the new edit dirty. The restore undo tests confirm that a synchronized edit can be undone in A and that undo after a switch cannot recreate the old record in B. All eleven checks passed in three consecutive repetitions on Chromium.

Two runner regressions in `src/sync/runner.test.ts` hold the account pull after membership settles without Web Locks. Clearing the destination or re-entering the same space must invalidate the prefetched page before any space write. Both reproduced on 81c1488, as did the wrong-space restore undo. Run them with `pnpm exec vitest run src/sync/runner.test.ts`.

At 72faedf, delaying the membership write for B until a competing writer installed A reproduced an attempted `B/personal` upload. The runner test queues this writer immediately before the membership put without Web Locks. The identity check, membership update and returned generation now share one IndexedDB writer. The test verifies the edit stays pending and only goes to A on retry. Additional tests change the destination during personal-space creation and deletion.

At 30acd7a, switching from B to C at the runner's final online check redirected a simulated deletion to C. Leaving and returning to B also dispatched a stale deletion. The runner now passes the rendered ID and captured generation through the queue. The lifecycle checks both immediately before dispatch and inside the post-response writer. Tests cover both interleavings, stale screen actions for all four membership operations, and a successful single deletion against the intended mock destination.

The web runner serializes sync and space transitions with interactive restore through Web Locks where available. The engine independently checks persisted space identity and generation before dispatch and within writes. The UI binds restore to the preview destination and checks it again inside the restore transaction. The harness catches only the explicit space-change rejection. The runner unit test verifies that sync waits for lock acquisition.

Browsers without Web Locks retain the in-tab queue and IndexedDB destination checks. Every browser the app is built for has Web Locks over HTTPS, so in production only a tab left open since before 17 December 2026 syncs without the lock.

[two-tabs.test.ts](../../src/sync/two-tabs.test.ts) covers every write without the lock. A second tab switches, leaves and re-enters, signs out or signs in as someone else right before each write of a sync, first load, restore, undo, switch, deletion and leave, and of sending what was set aside for an account. The database must end up exactly as that tab left it, with nothing sent. The runner tests cover what the runner asks the server for: sharing, exercise suggestions, backups, adding a client, joining a trainer and deleting the account. `e2e/switch.spec.ts` and `e2e/clients.spec.ts` repeat a deletion and a change of account through the screens and the real schema, with and without the lock.

The two-tab browser tests also passed with one tab on the build at 09bd19d and the other on this change, in both arrangements. That run was made by hand and isn't in CI.

## Reproduce

From the repository root with Node 26, pnpm dependencies and Playwright Chromium installed, run

```sh
pnpm exec tsc --noEmit
pnpm exec playwright test -c e2e/s4/playwright.config.ts --repeat-each=3 --workers=3 --reporter=list
```

Type checking passed. Across three repetitions the two controls passed six times and the five regressions failed fifteen times. The second command exits nonzero on the baseline test commit and passes with the fix. Use `-g control` to run just the controls. The dedicated config discovers [two-tabs.check.ts](../../e2e/s4/two-tabs.check.ts) explicitly. Default Playwright discovery and CI are unchanged. Assertions express the required safe outcome. Soft checks preserve the intermediate failure while allowing the follow-up sync to run.

## Observed order and state before the fix

The [browser harness](../../e2e/s4/harness.ts) bundles production lifecycle, sync, regeneration and restore modules in memory. Each case gets two pages on one intercepted origin, separate module state and a shared Chromium IndexedDB. No app server starts. The fake Remote records attempted pushes per tab as destination/kind/id and returns no conflicts. A is personal and B is shared. A missing cursor differs from a stored revision of zero. Gates hold responses, and partial-load checks wait for the committed revision because the next request can start before commit.

- Both controls passed. An ordinary B pull left only program `shared` and B revision 1 visible across tabs. With program, day and exercise at B revision 3, the missing plan appeared only after the final response and went to `B/setPlans/lift:w1:s1`.
- Delete, leave and forget ran separately. Tab 1 held B's first page. Tab 2 deleted B as trainer, left as client or cleared account state with forget. Both cursors, loading marker and rows were absent before release. They should stay absent. Instead the reply reinstated `shared` and B revision 1 with no shown space. Tab 2 then settled membership with only A and synced it. Expected empty A at revision 0. Actual A revision 0, stale B revision 1, `shared` still present and `A/programs/shared` sent in every case.
- Switch. Tab 1 held A's empty first page. Tab 2 switched to B and paused the next pull after B revision 3 committed. Releasing A should leave B loading with no plans and no A cursor. Instead B stayed shown at revision 3, its loading marker disappeared, A revision 0 returned and tab 1 sent `A/setPlans/lift:w1:s1`. Finishing B sent nothing from tab 2. The control shows B should have sent that plan.
- Restore. Tab 1 previewed one personal program. Tab 2 switched to B, paused at revision 1 and finished loading. Confirming via tab 1's stale status should leave only `shared`. Instead `private` joined it. Tab 2 synced B again and sent `B/programs/private`. B stayed at revision 1 and A's cursor remained absent.

## Limits

These checks force interleavings at the engine and lifecycle boundaries. They bypass runner scheduling, UI navigation, auth and SQL. Forget exercises the local clear used by sign-out and simulates the next personal membership. They change no accounts and don't check what the screens show. Restore calls the target, plan and apply functions with tab-local status, without rendering the dialog. A transport attempt establishes exposure to the adapter, not server acceptance. The fake does not persist accepted pushes or replay them. The tests above cover the runner, account changes and the screens. #109/#111 winner behavior, real service convergence and iPhone coverage remain separate work.
